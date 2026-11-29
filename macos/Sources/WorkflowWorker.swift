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

private struct SSDSnapshot: Codable {
    let volumeID: String
    let inventory: ArchiveInventory
}

final class WorkflowWorker {
    private var state = WorkflowStore.state()
    private var nextProbe = Date.distantPast
    private var lastDisk: String?
    private var diskSignature: String?
    private var signature: String?
    private var changedAt = Date.distantPast
    private var pendingSince: Date?
    private var lastRun = Date.distantPast
    private var nextIndex = Date.distantPast
    private var lastWrite = Date.distantPast

    init() { state.busy = false }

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
        if disk?.path != lastDisk {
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
            nextProbe = state.phase == "Fout" ? Date().addingTimeInterval(60) : .distantPast
            return
        }
        let failed = WorkflowCommand.directory.appendingPathComponent("failed")
        let unresolved = (try? FileManager.default.contentsOfDirectory(atPath: failed.path)) ?? []
        if !unresolved.isEmpty {
            state.phase = "Bewerking vraagt aandacht"
            state.detail = "Bekijk de mislukte sessie en probeer die opnieuw."
            return
        }

        guard Date() >= nextProbe else { return }
        nextProbe = Date().addingTimeInterval(60)
        guard config.phase == .local else {
            state.phase = disk == nil ? "Wacht op SSD" : "Werken op SSD"
            state.detail = disk == nil && !requests.isEmpty ? "Koppel de SSD om de wachtrij uit te voeren." :
                "Archiveren staat " + (config.archiveEnabled ? "aan." : "uit.")
            if let disk, Date() >= nextIndex { try refreshIndexes(config: config, disk: disk) }
            return
        }
        state.busy = true
        defer { state.busy = false }
        state.doneFiles = 0
        state.totalFiles = 0
        state.phase = "Wijzigingen scannen"
        try writeState()
        let source = try ArchiveInventory.scan(URL(fileURLWithPath: config.dataPath), excludingArchive: true)
        let targetURL = AppFiles.directory.appendingPathComponent("last-ssd-inventory.json")
        let target: ArchiveInventory
        if let disk {
            target = try ArchiveInventory.scan(disk, excludingArchive: true)
            let latest = try target.signature()
            if diskSignature != latest && Date() < nextIndex { try refreshDiskIndex(config: config, disk: disk) }
            diskSignature = latest
            try ProjectStore.write(SSDSnapshot(volumeID: config.volumeID, inventory: target), to: targetURL)
        } else {
            let cached = try ProjectStore.read(SSDSnapshot.self, from: targetURL)
            target = cached?.volumeID == config.volumeID ? cached!.inventory : ArchiveInventory(entries: [:])
        }
        let newSignature = try source.signature()
        if signature != newSignature {
            if Date() < nextIndex { try refreshActive(config: config, disk: disk) }
            signature = newSignature
            changedAt = Date()
            if pendingSince == nil { pendingSince = Date() }
        }
        if let disk, Date() >= nextIndex { try refreshIndexes(config: config, disk: disk) }
        let pending = ArchiveFiles.pending(source: source, target: target, contentDifferences: try contentDifferences(config))
        state.pendingFiles = pending.files
        state.pendingBytes = pending.bytes
        guard let disk else {
            state.phase = "Wacht op SSD"
            state.detail = "Achterstand geschat met de laatst bekende SSD-index."
            if Date() >= nextIndex {
                try refreshActive(config: config)
                nextIndex = Date().addingTimeInterval(24 * 3600)
            }
            return
        }
        let quiet = Date().timeIntervalSince(changedAt) >= 60
        let maximumWait = pendingSince.map { Date().timeIntervalSince($0) >= 300 } ?? false
        if config.testFolders?.automaticSync == false && pending.files > 0 {
            state.phase = "Klaar voor synchronisatie"
            state.detail = "Start de kopie via Synchroniseer nu, of schakel automatische synchronisatie in."
        } else if (quiet || maximumWait || Date().timeIntervalSince(lastRun) >= 3600) && pending.files > 0 {
            state.phase = "Synchronisatie ingepland"
            try WorkflowStore.enqueue(.sync)
        } else {
            state.phase = pending.files == 0 ? "Bijgewerkt" : "Wijzigingen verzameld"
            state.detail = pending.files == 0 ? "Werkdata op de SSD is bijgewerkt." : "Synchronisatie volgt na rust of uiterlijk vijf minuten."
        }
        if pending.files == 0 {
            // A completed comparison against the attached disk is also a successful sync check.
            try WorkflowStore.verify(disk, config: config)
            state.lastSuccess = Date()
            state.lastReminder = nil
            pendingSince = nil
        }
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
                    try engine.sync(contentDifferences: contentDifferences(current))
                    let inventory = try ArchiveInventory.scan(disk, excludingArchive: true)
                    try ProjectStore.write(SSDSnapshot(volumeID: current.volumeID, inventory: inventory),
                                           to: AppFiles.directory.appendingPathComponent("last-ssd-inventory.json"))
                    state.lastSuccess = Date()
                    lastRun = Date()
                    pendingSince = nil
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
                case .scan: break
                }
                try refreshIndexes(config: try WorkflowStore.config(), disk: disk)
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

    private var cachedDifferences: (revision: UUID, paths: Set<String>)?

    private func contentDifferences(_ config: WorkflowConfig) throws -> Set<String> {
        if let saved = cachedDifferences, saved.revision == config.revision { return saved.paths }
        var paths = Set<String>()
        if let work = try ProjectStore.read(ProjectIndex.self, from: ProjectIndex.cacheURL),
           let copy = try ProjectStore.read(ProjectIndex.self, from: WorkflowStore.diskIndex),
           work.sourcePath == config.dataPath, work.volumeID == config.volumeID, copy.volumeID == config.volumeID {
            work.root.contentDifferences(from: copy.root, into: &paths)
        }
        cachedDifferences = (config.revision, paths)
        return paths
    }

    private func scanningFile(_ name: String) throws {
        if Date().timeIntervalSince(lastWrite) >= 0.4 {
            state.detail = "Inhoud controleren · " + name
            try writeState()
            lastWrite = Date()
        }
    }

    private func refreshActive(config: WorkflowConfig, disk: URL? = nil) throws {
        let previous = try? ProjectStore.read(ProjectIndex.self, from: ProjectIndex.cacheURL)
        var active = try ProjectIndex.scan(source: URL(fileURLWithPath: config.dataPath), excluding: ["archief"],
                                           verifyContents: config.phase == .local, previous: previous?.volumeID == config.volumeID ? previous : nil, scanningFile: scanningFile)
        active.volumeID = config.volumeID
        if let disk { try WorkflowStore.verify(disk, config: config) }
        try ProjectStore.write(active, to: WorkflowStore.activeIndex)
        try ProjectStore.write(active, to: ProjectIndex.cacheURL)
        cachedDifferences = nil
    }

    private func refreshDiskIndex(config: WorkflowConfig, disk: URL) throws {
        let previous = try? ProjectStore.read(ProjectIndex.self, from: WorkflowStore.diskIndex)
        var catalog = try ProjectIndex.scan(source: disk, excluding: ["archief"], verifyContents: true,
                                            previous: previous?.volumeID == config.volumeID ? previous : nil, scanningFile: scanningFile)
        try WorkflowStore.verify(disk, config: config)
        catalog.volumeID = config.volumeID
        try ProjectStore.write(catalog, to: WorkflowStore.diskIndex)
        cachedDifferences = nil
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
        nextIndex = Date().addingTimeInterval(24 * 3600)
    }
}
