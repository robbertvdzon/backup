import AppKit
import UserNotifications

#if !ARCHIEF_TESTS
@main
enum WorkflowEntryPoint {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--workflow-worker") {
            WorkflowWorker().run()
        } else {
            BackupApp.main()
        }
    }
}

#endif

final class WorkflowWorker {
    private var state = WorkflowStore.state()
    private var nextProbe = Date.distantPast
    private var lastDisk: String?
    private var plannedSync: (id: UUID, revision: UUID, plan: WorkSyncPlan)?
    private var scheduleRevision: UUID?
    private var nextIndex = Date.distantPast
    private var lastWrite = Date.distantPast

    private let now: () -> Date

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
        state.busy = false
    }

    func run() {
        let url = AppFiles.directory.appendingPathComponent("worker.lock")
        try? FileManager.default.createDirectory(at: AppFiles.directory, withIntermediateDirectories: true)
        let descriptor = open(url.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return }
        state.busy = false
        state.phase = "Wacht"
        while true {
            step()
            Thread.sleep(forTimeInterval: 2)
        }
    }

    func step() {
        do { try tick() } catch {
            state.phase = "Fout"
            state.detail = error.localizedDescription
            state.busy = false
        }
        state.heartbeat = Date()
        try? ProjectStore.write(state, to: WorkflowState.url)
    }

    func simulateMissedWeek() {
        guard AppFiles.testing, let config = try? WorkflowStore.config(), config.phase == .local,
              WorkflowStore.disk(for: config) == nil else { return }
        state.lastSuccess = Date().addingTimeInterval(-8 * 86400)
        state.lastReminder = nil
        nextReminderAttempt = .distantPast
        step()
    }

    private func tick() throws {
        let config = try WorkflowStore.config()
        if config.phase == .local, let pair = config.testFolders {
            guard AppFiles.testing, try TestDirectoryID(URL(fileURLWithPath: config.dataPath)) == pair.workID else {
                throw WorkflowError("De gekozen werkmap is niet beschikbaar of is vervangen.")
            }
        }
        guard config.isConfigured else { state.detail = "Kies eerst een SSD."; return }
        if state.monitoredVolume != config.volumeID ||
            (state.monitoredDataPath != nil && state.monitoredDataPath != config.dataPath) {
            if state.monitoredVolume != nil { state = WorkflowState() }
            state.monitoredVolume = config.volumeID
        }
        state.monitoredDataPath = config.dataPath
        if config.phase == .local {
            if state.monitoringSince == nil { state.monitoringSince = Date() }
        }
        defer {
            if config.phase == .local && state.reminderDue(at: Date()) { sendReminder() }
        }
        let disk = WorkflowStore.disk(for: config)
        if scheduleRevision != config.revision {
            nextProbe = .distantPast
            nextIndex = .distantPast
            plannedSync = nil
            scheduleRevision = config.revision
        }
        if disk?.path != lastDisk {
            plannedSync = nil
            nextProbe = .distantPast
            nextIndex = .distantPast
            if let disk {
                if config.phase == .local && config.testFolders == nil { try refreshAlias(config: config, disk: disk) }
                if !AppFiles.testing {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                    process.arguments = [Bundle.main.bundleURL.path, "--args", "--show-workflow"]
                    try? process.run()
                    DistributedNotificationCenter.default().post(
                        name: Notification.Name("nl.robbertvdzon.werkmapbackup.showWorkflow"), object: nil)
                }

            }
            lastDisk = disk?.path
        }
        if disk != nil { state.lastSeenDisk = Date() }
        let requests = (try? FileManager.default.contentsOfDirectory(
            at: WorkflowCommand.directory, includingPropertiesForKeys: nil)) ?? []
        if let disk, let request = requests.filter({ $0.pathExtension == "json" }).sorted(by: { $0.path < $1.path }).first {
            try execute(request, config: config, disk: disk)
            nextProbe = now().addingTimeInterval(TimeInterval(config.workMinutes * 60))
            return
        }
        let failed = WorkflowCommand.directory.appendingPathComponent("failed")
        let unresolved = (try? FileManager.default.contentsOfDirectory(atPath: failed.path)) ?? []
        if !unresolved.isEmpty {
            state.phase = "Bewerking vraagt aandacht"
            state.detail = "Bekijk de mislukte sessie en probeer die opnieuw."
            return
        }

        guard now() >= nextProbe else { return }
        nextProbe = now().addingTimeInterval(TimeInterval(config.workMinutes * 60))
        if config.phase == .ssd {
            state.phase = disk == nil ? "Wacht op SSD" : "Werken op SSD"
            if let disk, now() >= nextIndex { try refreshIndexes(config: config, disk: disk) }
            return
        }
        state.busy = true
        defer { state.busy = false }
        try WorkflowStore.locked {
            guard try WorkflowStore.config().revision == config.revision else { return }
            let plan = try scanWork(config, disk: disk)
            if let disk {
                if now() >= nextIndex { try refreshArchive(config: config, disk: disk) }
                try finishScan(plan, config: config, disk: disk)
            } else {
                state.phase = "Wacht op SSD"
                state.detail = "Achterstand geschat met de laatst bekende SSD-index."
            }
        }
        nextProbe = now().addingTimeInterval(TimeInterval(config.workMinutes * 60))
    }

    private func scanWork(_ config: WorkflowConfig, disk: URL?) throws -> WorkSyncPlan {
        state.phase = "Werkmap en SSD vergelijken"
        state.doneFiles = 0
        state.totalFiles = 0
        try writeState()
        let work = try refreshActive(config: config, disk: disk)
        let mirror: ProjectIndex?
        if let disk { mirror = try refreshDiskIndex(config: config, disk: disk) }
        else {
            let previous = try ProjectStore.read(ProjectIndex.self, from: WorkflowStore.diskIndex)
            mirror = previous?.volumeID == config.volumeID ? previous : nil
        }
        let plan = WorkSyncPlan(work: work, disk: mirror)
        state.pendingFiles = plan.count
        state.pendingBytes = plan.bytes
        return plan
    }

    private func finishScan(_ plan: WorkSyncPlan, config: WorkflowConfig, disk: URL) throws {
        try WorkflowStore.verify(disk, config: config)
        guard plan.complete else { throw WorkflowError("Scan onvolledig. Controleer de toegangsrechten en scan opnieuw.") }
        if let conflict = plan.conflict { throw WorkflowError("Bestand/map-conflict bij " + conflict) }
        if plan.count == 0 {
            state.phase = "Bijgewerkt"
            state.lastSuccess = Date()
            state.lastReminder = nil
        } else if config.shouldSync && WorkflowStore.queued(in: WorkflowCommand.directory.appendingPathComponent("failed")).isEmpty {
            if !WorkflowStore.queued().contains(where: { $0.kind == .sync }) {
                let id = try WorkflowStore.enqueue(.sync)
                plannedSync = (id, config.revision, plan)
            }
            state.phase = "Synchronisatie ingepland"
        } else { state.phase = "Klaar voor synchronisatie" }
        state.detail = ""
    }

    private var nextReminderAttempt = Date.distantPast

    private func sendReminder() {
        guard Date() >= nextReminderAttempt else { return }
        nextReminderAttempt = Date().addingTimeInterval(3600)

#if ARCHIEF_TESTS
        state.lastReminder = Date()
#else
        let content = UNMutableNotificationContent()
        content.title = (AppFiles.testing ? "Testomgeving · " : "") + "Werkmap al een week niet gesynchroniseerd"
        content.body = "Koppel de SSD en controleer de synchronisatie in Archief."
        content.sound = .default
        let request = UNNotificationRequest(identifier: AppFiles.testing ? "archief.test.sync-week" : "archief.sync-week", content: content, trigger: nil)
        // The worker owns state on this thread. Record only successfully submitted notifications.
        let result = DispatchSemaphore(value: 0)
        let success = DispatchSemaphore(value: 0)
        UNUserNotificationCenter.current().add(request) { error in
            if error == nil { success.signal() }
            result.signal()
        }
        if result.wait(timeout: .now() + 5) == .success, success.wait(timeout: .now()) == .success {
            state.lastReminder = Date()
        }
#endif
    }

    private func refreshAlias(config: WorkflowConfig, disk: URL) throws {
        let alias = URL(fileURLWithPath: config.aliasPath)
        try WorkflowStore.verify(disk, config: config)
        let old = try FileManager.default.destinationOfSymbolicLink(atPath: alias.path)
        guard old == config.diskHint || alias.resolvingSymlinksInPath().path == disk.path else {
            throw WorkflowError("De koppeling ~/externeSSD is gewijzigd. Controleer Instellingen.")
        }
        if old != disk.path {
            let temporary = alias.deletingLastPathComponent().appendingPathComponent(".werkmap-ssd-link-" + UUID().uuidString)
            try FileManager.default.createSymbolicLink(at: temporary, withDestinationURL: disk)
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard rename(temporary.path, alias.path) == 0 else { throw POSIXError(.EIO) }
            try WorkflowStore.locked {
                var changed = try WorkflowStore.config()
                guard changed.volumeID == config.volumeID else { throw WorkflowError("De SSD-instelling is gewijzigd.") }
                changed.diskHint = disk.path
                try ProjectStore.write(changed, to: WorkflowConfig.url)
            }
        }
    }

    private func writeState() throws {
        state.heartbeat = Date()
        try ProjectStore.write(state, to: WorkflowState.url)
    }

    private func execute(_ file: URL, config: WorkflowConfig, disk: URL) throws {
        guard let command = try ProjectStore.read(WorkflowCommand.self, from: file) else { return }
        let sessionURL = WorkflowSession.directory.appendingPathComponent(command.created.timeIntervalSince1970.description + "-" + command.id.uuidString + ".json")
        var session = (try? ProjectStore.read(WorkflowSession.self, from: sessionURL)) ??
            WorkflowSession(id: command.id, started: Date(), action: command.kind.rawValue, result: "Bezig", log: [])
        state.busy = true
        state.doneFiles = 0
        state.totalFiles = 0
        state.detail = ""
        state.phase = "Opdracht voorbereiden"
        try writeState()
        do {
            try WorkflowStore.locked {
                let current = try WorkflowStore.config()
                guard current.revision == command.revision else {
                    throw WorkflowError("De instellingen zijn gewijzigd sinds deze opdracht. Maak de opdracht opnieuw.")
                }
                let engine = ArchiveWorkflow(config: current, disk: disk, validate: {
                    try WorkflowStore.verify(disk, config: current)
                }) { phase, done, total in
                    let phaseChanged = phase != self.state.phase
                    self.state.phase = phase
                    self.state.doneFiles = done
                    self.state.totalFiles = total
                    if session.log.last != phase {
                        session.log.append(phase)
                        try ProjectStore.write(session, to: sessionURL)
                    }
                    if phaseChanged || Date().timeIntervalSince(self.lastWrite) > 0.25 || done == total {
                        try self.writeState()
                        self.lastWrite = Date()
                    }
                }
                switch command.kind {
                case .sync:
                    let plan: WorkSyncPlan
                    if let saved = plannedSync, saved.id == command.id, saved.revision == current.revision { plan = saved.plan }
                    else { plan = try scanWork(current, disk: disk) }
                    plannedSync = nil
                    try engine.sync(plan: plan)
                    if plan.count > 0 {
                        // Reload only SSD folders touched by this copy. The local tree was just scanned.
                        let affected = Set(plan.directories.map { $0.folder.id })
                        let copy = try refreshDiskIndex(config: current, disk: disk, priorScan: plan.diskIndex, revisit: affected)
                        let remaining = WorkSyncPlan(work: plan.workIndex, disk: copy)
                        state.pendingFiles = remaining.count
                        state.pendingBytes = remaining.bytes
                        guard remaining.complete && remaining.count == 0 else {
                            throw WorkflowError("De SSD veranderde tijdens de synchronisatie. Scan opnieuw.")
                        }
                    }
                    state.lastSuccess = Date()
                    state.lastReminder = nil
                case .archive:
                    try engine.archive(paths: command.paths, id: command.id)
                    try clearChoices(command.paths, source: current.dataPath)
                case .restore:
                    try engine.restore(paths: command.paths, id: command.id)
                    try clearChoices(command.paths, source: current.volumeID + "|" + current.dataPath, restoring: true)
                case .migrate:
                    let updated = try engine.migrate(id: command.id)
                    try ProjectStore.write(updated, to: WorkflowConfig.url)
                    state.monitoringSince = Date()
                    state.lastSuccess = Date()
                case .scan:
                    if current.phase == .local {
                        let plan = try scanWork(current, disk: disk)
                        try refreshArchive(config: current, disk: disk)
                        try finishScan(plan, config: current, disk: disk)
                    } else { try refreshIndexes(config: current, disk: disk) }
                }
                if command.kind != .scan && command.kind != .sync {
                    plannedSync = nil
                    let updated = try WorkflowStore.config()
                    if updated.phase == .local {
                        let plan = try scanWork(updated, disk: disk)
                        try refreshArchive(config: updated, disk: disk)
                        try finishScan(plan, config: updated, disk: disk)
                    } else { try refreshIndexes(config: updated, disk: disk) }
                    scheduleRevision = updated.revision
                }
            }
            session.result = "Geslaagd"
            state.phase = "Gereed"
            state.detail = ""
            try FileManager.default.removeItem(at: file)
            state.lastCompletion = command.completion
            state.completedAt = Date()
        } catch {
            session.result = "Mislukt"
            session.log.append(error.localizedDescription)
            state.phase = "Fout"
            state.detail = error.localizedDescription
            if command.kind == .sync || command.kind == .scan {
                // Transient scan/write failures are retried by the schedule, without blocking archive recovery.
                try? FileManager.default.removeItem(at: file)
            } else {
                let failed = WorkflowCommand.directory.appendingPathComponent("failed")
                try FileManager.default.createDirectory(at: failed, withIntermediateDirectories: true)
                let destination = failed.appendingPathComponent(file.lastPathComponent)
                if !FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.moveItem(at: file, to: destination)
                }
            }
            if let current = try? WorkflowStore.config() { try? refreshIndexes(config: current, disk: disk) }
        }
        session.finished = Date()
        state.busy = false
        try ProjectStore.write(session, to: sessionURL)
        try writeState()
    }

    private func clearChoices(_ paths: [String], source: String, restoring: Bool = false) throws {
        _ = try ProjectStore.update(ArchiveSelection.self, at: ArchiveSelection.fileURL(for: source, restoring: restoring), fallback: .init()) {
            $0.paths = $0.paths.filter { selected in
                !paths.contains { selected == $0 || selected.hasPrefix($0 + "/") }
            }
        }
    }

    private func scanningFile(_ name: String) throws {
        if Date().timeIntervalSince(lastWrite) >= 0.4 {
            state.detail = "Inhoud controleren · " + name
            try writeState()
            lastWrite = Date()
        }
    }

    @discardableResult private func refreshActive(config: WorkflowConfig, disk: URL? = nil) throws -> ProjectIndex {
        let previous = try? ProjectStore.read(ProjectIndex.self, from: ProjectIndex.cacheURL)
        var active = try ProjectIndex.scan(source: URL(fileURLWithPath: config.dataPath), excluding: ["archief"],
                                           verifyContents: config.phase == .local, previous: previous?.volumeID == config.volumeID ? previous : nil, scanningFile: scanningFile)
        active.volumeID = config.volumeID
        if let disk { try WorkflowStore.verify(disk, config: config) }
        try ProjectStore.write(active, to: WorkflowStore.activeIndex)
        try ProjectStore.write(active, to: ProjectIndex.cacheURL)
        return active
    }

    @discardableResult private func refreshDiskIndex(config: WorkflowConfig, disk: URL, priorScan: ProjectIndex? = nil, revisit: Set<String>? = nil) throws -> ProjectIndex {
        let previous = priorScan ?? (try? ProjectStore.read(ProjectIndex.self, from: WorkflowStore.diskIndex))
        var catalog = try ProjectIndex.scan(source: disk, excluding: ["archief"], verifyContents: true,
                                            previous: previous?.volumeID == config.volumeID ? previous : nil, revisit: revisit, scanningFile: scanningFile)
        try WorkflowStore.verify(disk, config: config)
        catalog.volumeID = config.volumeID
        try ProjectStore.write(catalog, to: WorkflowStore.diskIndex)
        return catalog
    }

    private func refreshIndexes(config: WorkflowConfig, disk: URL) throws {
        let previous = (state.phase, state.busy, state.doneFiles, state.totalFiles, state.detail)
        state.detail = ""
        state.phase = config.phase == .local ? "Mappen scannen en inhoud vergelijken" : "Mappen scannen"
        state.busy = true
        state.doneFiles = 0
        state.totalFiles = 0
        try writeState()
        defer { (state.phase, state.busy, state.doneFiles, state.totalFiles, state.detail) = previous }
        try WorkflowStore.verify(disk, config: config)
        let source = URL(fileURLWithPath: config.dataPath)
        if config.phase == .ssd && source.resolvingSymlinksInPath().standardizedFileURL.path != disk.standardizedFileURL.path {
            throw WorkflowError("~/data verwijst niet naar de ingestelde SSD.")
        }
        try refreshActive(config: config, disk: disk)
        if config.phase == .local { try refreshDiskIndex(config: config, disk: disk) }
        try refreshArchive(config: config, disk: disk)
    }

    private func refreshArchive(config: WorkflowConfig, disk: URL) throws {
        let archive = disk.appendingPathComponent("archief")
        if FileManager.default.fileExists(atPath: archive.path) {
            let previousArchive = try? ProjectStore.read(ProjectIndex.self, from: WorkflowStore.archiveIndex)
            var catalog = try ProjectIndex.scan(source: archive, previous: previousArchive?.volumeID == config.volumeID ? previousArchive : nil)
            catalog.volumeID = config.volumeID
            try WorkflowStore.verify(disk, config: config)
            try ProjectStore.write(catalog, to: WorkflowStore.archiveIndex)
        } else {
            try WorkflowStore.verify(disk, config: config)
            if FileManager.default.fileExists(atPath: WorkflowStore.archiveIndex.path) {
                try FileManager.default.removeItem(at: WorkflowStore.archiveIndex)
            }
        }
        nextIndex = now().addingTimeInterval(TimeInterval(config.archiveHours * 3600))
    }
}
