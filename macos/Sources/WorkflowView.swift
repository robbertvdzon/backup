import AppKit
import ServiceManagement
import SwiftUI
import UserNotifications

struct WorkflowView: View {
    let reset: () -> Void
    private enum Panel: String, Identifiable { case activity = "Activiteit", settings = "Instellingen"; var id: Self { self } }
    @State private var panel: Panel?
    @State private var config = WorkflowConfig()
    @State private var state = WorkflowState()
    @State private var active: ProjectIndex?
    @State private var diskCatalog: ProjectIndex?
    @State private var failed: [WorkflowCommand] = []
    @State private var archive: ProjectIndex?
    @State private var sessions: [WorkflowSession] = []
    @State private var requests: [WorkflowCommand] = []
    @State private var selectedSession: UUID?
    @State private var online = false
    @State private var notice: String?
    @State private var migrateAfterDismiss = false
    @State private var confirmation: WorkflowCommand.Kind?
    @State private var paths: [String] = []
    @State private var draftSSD = ""
    @State private var draftWork = ""
    @State private var applyingFolders = false
    @State private var confirmReset = false
    @State private var serviceStatus = SMAppService.Status.notRegistered
    @State private var notificationStatus = UNAuthorizationStatus.notDetermined
    @State private var indexDates: [URL: Date] = [:]
    @State private var initialLoad = true
    @State private var scanning = false
    @AppStorage("selectionSourcePath") private var planningPath = AppFiles.source
    private var service: SMAppService { .agent(plistName: "nl.robbertvdzon.werkmapbackup.workflow.plist") }
    private var runnerActive: Bool { AppFiles.testing || serviceStatus == .enabled }
    private var savedSSD: String { config.testFolders == nil ? "~/ssd" : (config.diskHint as NSString).abbreviatingWithTildeInPath }
    private var savedWork: String { config.testFolders == nil ? "~/data" : (config.dataPath as NSString).abbreviatingWithTildeInPath }
    private var editedFolders: Bool { AppFiles.testing && (draftSSD != savedSSD || draftWork != savedWork) }
    private var cannotApply: Bool { applyingFolders || state.busy || scanning || !requests.isEmpty }

    private var phase: String {
        config.phase == .local ? "Lokaal werken" : config.archiveEnabled ? "Archiveren op SSD" : "Selectie voorbereiden"
    }
    private var overdue: Bool {
        guard config.phase == .local, let date = state.lastSuccess ?? state.monitoringSince else { return false }
        return Date().timeIntervalSince(date) >= 7 * 86400
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 12) {
                Image(systemName: "archivebox.fill").font(.system(size: 25)).foregroundStyle(.teal)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Archief").font(.system(size: 27, weight: .semibold))
                    Text((AppFiles.testing ? "Testomgeving · " : "") + phase).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if AppFiles.testing {
                    Toggle("Test-SSD gekoppeld", isOn: Binding(get: { online }, set: { _ in
                        do { try TestWorkspace.toggleDisk(); online = WorkflowStore.disk(for: config) != nil }
                        catch { notice = error.localizedDescription }
                    })).toggleStyle(.switch).disabled(state.busy)
                }
                Button {
                    draftSSD = savedSSD
                    draftWork = savedWork
                    notice = nil
                    panel = .settings
                } label: { Image(systemName: "gearshape") }
                    .accessibilityLabel("Instellingen").help("Instellingen")
            }
            operationStatus
            ProjectPlanner(active: active, mirror: diskCatalog, archive: archive, config: config, busy: state.busy || initialLoad || scanning,
                           online: online, requests: requests, enableArchive: {
                var changed = config
                changed.archiveEnabled = true
                saveConfig(changed)
            }) { kind, selected in
                paths = selected
                confirmation = kind
            }
            if !requests.isEmpty && !online {
                Label("Koppel de SSD om de wachtrij uit te voeren · \(requests.count) opdracht(en)", systemImage: "externaldrive.badge.exclamationmark")
                    .font(.callout.weight(.medium)).foregroundStyle(.orange)
            }
            if overdue {
                Label("De werkmap is al een week niet gesynchroniseerd. Controleer de SSD.", systemImage: "clock.badge.exclamationmark")
                    .foregroundStyle(.orange)
            }
            if let notice {
                HStack {
                    Text(notice).textSelection(.enabled)
                    Spacer()
                    Button { self.notice = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                }.font(.callout)
            }
            HStack {
                if !online, let catalog = archive ?? active {
                    Text("Index van " + catalog.scannedAt.formatted(date: .abbreviated, time: .shortened)).lineLimit(1)
                }
                Spacer()
                Button { scan() } label: { Label("Scan mappen", systemImage: "arrow.clockwise") }
                    .disabled(state.busy || scanning || (config.isConfigured && !online && config.phase == .ssd))
                if config.phase == .local { syncButton }
                Text(AppFiles.buildDescription).font(.caption2)
            }.font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .sheet(item: $panel, onDismiss: {
            if migrateAfterDismiss { migrateAfterDismiss = false; confirmation = .migrate }
        }) { item in
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(item.rawValue).font(.title2.bold())
                    Spacer()
                    if item == .settings && editedFolders {
                        Button("Annuleer") { panel = nil }.keyboardShortcut(.cancelAction).disabled(applyingFolders)
                        Button("Bewaar mappen") { applyFolders() }.keyboardShortcut(.defaultAction).disabled(cannotApply)
                    } else {
                        Button("Gereed") { panel = nil }.keyboardShortcut(.cancelAction).disabled(applyingFolders)
                    }
                }
                if item == .settings { settings } else { status; activity }
                if let notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
            }.padding(22).frame(width: 660, height: 520)
            .alert("Testomgeving opnieuw beginnen?", isPresented: $confirmReset) {
                Button("Annuleer", role: .cancel) {}
                Button("Begin opnieuw", role: .destructive) { panel = nil; reset() }
            } message: { Text(config.testFolders == nil ? "De testbestanden, keuzes en opdrachten worden vervangen door de oorspronkelijke voorbeelden." : "De oefeninstellingen en wachtrij worden gewist en de voorbeeldbestanden worden geopend. Je eigen SSD-map en werkmap blijven bewaard.") }
        }
        .alert(confirmation == .migrate ? "Overgaan naar lokaal werken?" : confirmation == .restore ? "Selectie terugzetten?" : "Selectie archiveren?", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        )) {
            Button("Annuleer", role: .cancel) {}
            Button(online ? "Start" : "Zet in wachtrij") {
                if let kind = confirmation { enqueue(kind, paths: paths) }
                confirmation = nil
            }
        } message: {
            if !online { Text("Koppel de SSD om deze opdracht uit te voeren. De opdracht blijft bewaard als je Archief sluit. Sluit de betrokken projecten voordat je de SSD koppelt.") }
            else if confirmation == .migrate { Text("Sluit de projecten. Archief kopieert de actieve bestanden naar de lokale werkmap en controleert ze vóór het omschakelen.") }
            else { Text("Sluit de geselecteerde projecten. " + (confirmation == .restore ? "De mappen gaan terug naar de werkmap." : "De mappen verhuizen naar het archief op de SSD.")) }
        }
        .task {
            while !Task.isCancelled {
                await refresh()
                do { try await Task.sleep(for: .milliseconds((state.busy || !requests.isEmpty) ? 300 : 1000)) } catch { return }
            }
        }
    }

    private var operationStatus: some View {
        let error = ["Fout", "Bewerking vraagt aandacht"].contains(state.phase)
        let running = state.busy || scanning || initialLoad
        let pending = requests.first
        let heading: String
        if scanning || initialLoad { heading = "Mappenlijst laden" }
        else if state.busy || error { heading = state.phase }
        else if let pending { heading = online ? title(pending.kind) + " staat klaar" : "Opdracht wacht op de SSD" }
        else if !config.isConfigured { heading = "Kies een SSD in Instellingen" }
        else if !runnerActive { heading = "Achtergrondproces staat uit" }
        else if !online { heading = "SSD losgekoppeld" }
        else if config.phase == .local && state.pendingFiles > 0 { heading = size(state.pendingBytes) + " te kopiëren" }
        else if let last = state.lastCompletion { heading = last }
        else { heading = config.phase == .local ? "Lokale werkmap" : (config.archiveEnabled ? "Klaar om te archiveren" : "Kies mappen voor het archief") }

        let connection = online ? "SSD gekoppeld" : "SSD losgekoppeld"
        let automatic = !config.shouldSync ? "Automatische sync uit" : "Automatische sync aan"
        let context = config.phase == .local ? connection + " · " + automatic : connection
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if running { ProgressView().controlSize(.small) }
                else { Image(systemName: error ? "exclamationmark.triangle.fill" : pending != nil || state.pendingFiles > 0 ? "clock" : online ? "checkmark.circle.fill" : "externaldrive")
                    .foregroundStyle(error ? Color.orange : online ? .teal : .secondary) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(heading).font(.callout.weight(.semibold)).lineLimit(2)
                    Text(error || (state.busy && state.detail.hasPrefix("Inhoud controleren")) ? state.detail : context).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                if running && state.totalFiles > 0 {
                    Text("\(state.doneFiles) van \(state.totalFiles) onderdelen").font(.caption).monospacedDigit()
                } else if heading == state.lastCompletion, let date = state.completedAt {
                    Text(date, style: .time).font(.caption).foregroundStyle(.secondary)
                }
                Button { panel = .activity } label: { Label("Activiteit", systemImage: "waveform.path.ecg") }
            }
            if state.busy && state.totalFiles > 0 {
                ProgressView(value: Double(state.doneFiles), total: Double(state.totalFiles)).tint(.teal)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background((error ? Color.orange : Color.teal).opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private var syncButton: some View {
        Button { enqueue(.sync) } label: {
            Label("Synchroniseer nu", systemImage: "externaldrive.badge.plus")
        }
        .disabled(state.busy || scanning || !online || !runnerActive || requests.contains { $0.kind == .sync })
        .help("Kopieer nieuwe en gewijzigde bestanden uit de werkmap naar de SSD.")
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(state.phase).font(.headline)
            if !state.detail.isEmpty { Text(state.detail) }
            if state.busy, state.totalFiles > 0 { ProgressView(value: Double(state.doneFiles), total: Double(state.totalFiles)) }
            if config.phase == .local {
                Text("Nog te kopiëren: \(state.pendingFiles) onderdelen · " + size(state.pendingBytes))
                Text("Laatste geslaagde synchronisatie: " + (state.lastSuccess?.formatted() ?? "nog geen"))
                syncButton
            }
            ForEach(requests) { item in
                Text("Wachtrij · " + title(item.kind) + " " + item.paths.joined(separator: ", ")).lineLimit(2)
            }
            ForEach(failed) { item in
                Button("Hervat " + title(item.kind).lowercased() + " · " + item.paths.joined(separator: ", ")) { retry(item.id) }
                    .disabled(state.busy)
            }
            Text("Backblaze en Syncthing · status onbekend").foregroundStyle(.secondary)
        }.font(.callout)
    }

    private func title(_ kind: WorkflowCommand.Kind) -> String {
        switch kind { case .sync: return "Synchroniseren"; case .scan: return "Scan mappen"
        case .archive: return "Archiveren"; case .restore: return "Terugzetten"; case .migrate: return "Overgaan naar lokaal werken" }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 16) {
            if AppFiles.testing {
                settingsGroup("Eigen testmappen") {
                    folderField("SSD-map", value: $draftSSD)
                    folderField("Werkmap", value: $draftWork)
                    if config.testFolders == nil && !editedFolders {
                        Button("Gebruik deze mappen") { applyFolders() }.disabled(cannotApply)
                    }
                    Text("Een symlink naar de SSD start de SSD-fase. Een zelfstandige werkmap start de lokale fase.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            settingsGroup("Werkplek") {
                LabeledContent("Fase", value: phase)
                if !AppFiles.testing { LabeledContent("SSD", value: config.diskHint.isEmpty ? "Nog niet gekozen" : config.diskHint) }
                if !AppFiles.testing && !config.isConfigured {
                    Button("Kies map voor archiefselectie…") {
                        let picker = NSOpenPanel()
                        picker.canChooseFiles = false
                        picker.canChooseDirectories = true
                        if picker.runModal() == .OK, let url = picker.url {
                            planningPath = url.path
                            active = nil
                            scan()
                        }
                    }.disabled(scanning)
                }
                if !AppFiles.testing { Button("Kies SSD…") { chooseDisk() }.disabled(state.busy || !requests.isEmpty || config.phase == .local) }
                if !runnerActive { Button(serviceStatus == .requiresApproval ? "Keur achtergrondproces goed…" : "Start achtergrondproces") { activate() }.disabled(!config.isConfigured) }
                Toggle("Archiveren inschakelen", isOn: Binding(get: { config.archiveEnabled }, set: { enabled in
                    var changed = config; changed.archiveEnabled = enabled; saveConfig(changed)
                })).disabled(state.busy || !config.isConfigured || !requests.isEmpty || (config.phase == .local && config.testFolders == nil))
                HStack(spacing: 18) {
                    if config.phase == .local {
                        Picker("Werkmap scannen", selection: Binding(get: { config.workMinutes }, set: { minutes in
                            var changed = config; changed.scanMinutes = minutes; saveConfig(changed)
                        })) {
                            ForEach(WorkflowConfig.scanIntervals, id: \.self) { Text($0 == 1 ? "Elke minuut" : "Elke \($0) min").tag($0) }
                        }
                    }
                    Picker(config.phase == .ssd ? "SSD scannen" : "Archief scannen", selection: Binding(get: { config.archiveHours }, set: { hours in
                        var changed = config; changed.archiveScanHours = hours; saveConfig(changed)
                    })) {
                        ForEach(WorkflowConfig.archiveIntervals, id: \.self) { Text("Elke \($0) uur").tag($0) }
                    }
                }.disabled(state.busy || !requests.isEmpty)
                if config.phase == .local {
                    Toggle("Synchroniseer na de scan", isOn: Binding(get: { config.shouldSync }, set: { enabled in
                        var changed = config; changed.syncAfterScan = enabled; saveConfig(changed)
                    })).disabled(state.busy || !requests.isEmpty)
                }
                if config.phase == .ssd {
                    Button("Overgang naar lokaal werken…") {
                        paths = []
                        migrateAfterDismiss = true
                        panel = nil
                    }.disabled(!runnerActive || state.busy || !online || !config.archiveEnabled || !requests.isEmpty)
                }
                if !AppFiles.testing && runnerActive {
                    Button("Stop achtergrondproces") {
                        do { try service.unregister(); serviceStatus = service.status } catch { notice = error.localizedDescription }
                    }.disabled(state.busy || !requests.isEmpty)
                }
            }
            HStack(alignment: .top, spacing: 22) {
                settingsGroup("Synchronisatiemeldingen") {
                    Text("Na zeven dagen zonder geslaagde synchronisatie krijg je dagelijks een herinnering totdat de werkmap weer bij is.")
                    if notificationStatus == .authorized { Label("Mac-meldingen toegestaan", systemImage: "bell.fill") }
                    else if notificationStatus == .denied {
                        Button("Open meldingsinstellingen van macOS") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") { NSWorkspace.shared.open(url) }
                        }
                    } else { Button("Sta meldingen toe…") { requestNotifications() } }
                }
                settingsGroup("Testomgeving") {
                    if AppFiles.testing {
                        Button("Toon testwerkmap in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: config.dataPath)) }
                            .disabled(config.phase == .ssd && !online)
                        if config.phase == .local {
                            Button("Simuleer acht dagen zonder sync") {
                                TestRunner.shared.simulateMissedWeek()
                                panel = nil
                            }.disabled(online || state.busy)
                        }
                        Button("Begin opnieuw…") { confirmReset = true }.disabled(state.busy || scanning || applyingFolders)
                    } else {
                        Button("Open testomgeving") {
                            let setup = NSWorkspace.OpenConfiguration()
                            setup.createsNewApplicationInstance = true
                            setup.arguments = ["--testomgeving"]
                            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: setup) { _, error in
                                if let error { DispatchQueue.main.async { notice = error.localizedDescription } }
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .toggleStyle(.switch).controlSize(.small)
    }

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Divider()
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func folderField(_ title: String, value: Binding<String>) -> some View {
        HStack {
            Text(title).frame(width: 62, alignment: .leading)
            TextField(title, text: value).labelsHidden().textFieldStyle(.roundedBorder)
            Button("Kies…") {
                let picker = NSOpenPanel()
                picker.title = title
                picker.resolvesAliases = false
                picker.canChooseFiles = false
                picker.canChooseDirectories = true
                picker.directoryURL = URL(fileURLWithPath: expanded(value.wrappedValue), isDirectory: true)
                if picker.runModal() == .OK, let url = picker.url { value.wrappedValue = url.path }
            }.accessibilityLabel("Kies " + title.lowercased())
        }
    }

    private func expanded(_ path: String) -> String { (path as NSString).expandingTildeInPath }

    private func applyFolders() {
        let ssd = expanded(draftSSD)
        let work = expanded(draftWork)
        guard ssd.hasPrefix("/"), work.hasPrefix("/") else { notice = "Vul twee volledige mappaden in."; return }
        applyingFolders = true
        Task {
            defer { applyingFolders = false }
            do {
                try await TestRunner.shared.chooseFolders(ssd: URL(fileURLWithPath: ssd), work: URL(fileURLWithPath: work))
                initialLoad = true
                indexDates = [:]
                active = nil
                archive = nil
                await refresh()
                notice = "Testmappen ingesteld."
                panel = nil
            } catch { notice = error.localizedDescription }
        }
    }

    private var activity: some View {
        HSplitView {
            List(selection: $selectedSession) {
                ForEach(sessions) { session in
                    VStack(alignment: .leading, spacing: 4) {
                        Text((WorkflowCommand.Kind(rawValue: session.action).map(title) ?? session.action) + " · " + session.result)
                        Text(session.started.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                    }.tag(session.id)
                }
            }
            .frame(minWidth: 220, idealWidth: 280)
            if let session = sessions.first(where: { $0.id == selectedSession }) ?? sessions.first {
                VStack(alignment: .leading, spacing: 8) {
                    Text((WorkflowCommand.Kind(rawValue: session.action).map(title) ?? session.action) + " · " + session.result).font(.headline)
                    ScrollView {
                        Text(session.log.joined(separator: "\n"))
                            .font(.system(.callout, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }
                    if session.result == "Mislukt" {
                        Button("Probeer deze bewerking opnieuw") { retry(session.id) }.disabled(state.busy)
                    }
                }.padding(14)
            } else {
                Text("Uitvoeringen en meldingen verschijnen hier.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func retry(_ id: UUID) {
        do {
            let failed = WorkflowCommand.directory.appendingPathComponent("failed")
            let files = try FileManager.default.contentsOfDirectory(at: failed, includingPropertiesForKeys: nil)
            guard let file = files.first(where: { $0.lastPathComponent.contains(id.uuidString) }) else {
                throw WorkflowError("De oorspronkelijke opdracht ontbreekt.")
            }
            guard let command = try ProjectStore.read(WorkflowCommand.self, from: file),
                  command.volumeID == config.volumeID, command.dataPath == config.dataPath else {
                throw WorkflowError("Herstel eerst de oorspronkelijke SSD- en werkmapinstellingen voordat je deze bewerking hervat.")
            }
            let retry = WorkflowCommand(id: command.id, created: command.created, kind: command.kind,
                                        paths: command.paths, revision: config.revision,
                                        volumeID: config.volumeID, dataPath: config.dataPath)
            try ProjectStore.write(retry, to: WorkflowCommand.directory.appendingPathComponent(file.lastPathComponent))
            try FileManager.default.removeItem(at: file)
            notice = "Bewerking wordt hervat."
        } catch { notice = error.localizedDescription }
    }

    private func chooseDisk() {
        let panel = NSOpenPanel()
        panel.title = "Kies de hoofdmap van de externe SSD"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: config.dataPath)
        guard panel.runModal() == .OK, let selected = panel.url else { return }
        do {
            let disk = selected.resolvingSymlinksInPath()
            let values = try disk.resourceValues(forKeys: [.isVolumeKey, .volumeUUIDStringKey, .volumeIsInternalKey])
            guard values.isVolume == true, values.volumeIsInternal != true,
                  let id = values.volumeUUIDString else {
                throw WorkflowError("Kies de hoofdmap van een externe SSD met een volume-ID.")
            }
            guard URL(fileURLWithPath: config.dataPath).resolvingSymlinksInPath().standardizedFileURL.path == disk.standardizedFileURL.path else {
                throw WorkflowError("De werkmap moet naar de gekozen SSD verwijzen.")
            }
            var updated = config
            updated.volumeID = id
            updated.diskHint = disk.path
            saveConfig(updated)
        } catch { notice = error.localizedDescription }
    }

    private func saveConfig(_ value: WorkflowConfig) {
        do {
            let diskChanged = config.volumeID != value.volumeID
            try WorkflowStore.save(value)
            if diskChanged { initialLoad = true; active = nil; archive = nil; indexDates = [:] }
            config = try WorkflowStore.config()
            notice = "Instellingen opgeslagen."
        } catch { notice = error.localizedDescription }
    }

    private func activate() {
        do {
            if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            else { try service.register() }
            serviceStatus = service.status
            if serviceStatus == .enabled { requestNotifications() }
        } catch { notice = error.localizedDescription }
    }


    private func requestNotifications() {
        Task {
            do { _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
            catch { notice = error.localizedDescription }
            notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        }
    }

    private func size(_ bytes: Int64) -> String {
        bytes == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)
    }

    private func enqueue(_ kind: WorkflowCommand.Kind, paths: [String] = []) {
        do {
            try WorkflowStore.enqueue(kind, paths: paths)
            requests = WorkflowStore.queued()
            if kind == .migrate && !AppFiles.testing { requestNotifications() }
            notice = !runnerActive ? "Start het achtergrondproces in Instellingen om de wachtrij uit te voeren." :
                online ? nil : "Opdracht bewaard. Koppel de SSD als je zover bent."
        } catch { notice = error.localizedDescription }
    }

    private func scan() {
        if config.isConfigured && runnerActive && online { enqueue(.scan); return }
        let path = AppFiles.testing || config.isConfigured ? config.dataPath : planningPath
        scanning = true
        Task {
            defer { scanning = false }
            do {
                let current = config
                let previous = active
                let previousMirror = diskCatalog
                let disk = WorkflowStore.disk(for: current)
                let (work, copy) = try await Task.detached(priority: .utility) {
                    let compare = current.phase == .local
                    var work = try ProjectIndex.scan(source: URL(fileURLWithPath: path), excluding: ["archief"],
                                                     verifyContents: compare, previous: previous)
                    work.volumeID = current.volumeID
                    var copy: ProjectIndex?
                    if compare, let disk {
                        copy = try ProjectIndex.scan(source: disk, excluding: ["archief"], verifyContents: true, previous: previousMirror)
                        copy?.volumeID = current.volumeID
                    }
                    if let disk { try WorkflowStore.verify(disk, config: current) }
                    return (work, copy)
                }.value
                let currentPath = AppFiles.testing || config.isConfigured ? config.dataPath : planningPath
                // Selection-only installations may have no workflow.json yet. Their default
                // configuration has a fresh revision on each status poll during a long scan.
                guard currentPath == path, config.isConfigured == current.isConfigured,
                      !current.isConfigured || config.revision == current.revision else { return }
                if let copy {
                    try ProjectStore.write(copy, to: WorkflowStore.diskIndex)
                    diskCatalog = copy
                }
                try ProjectStore.write(work, to: ProjectIndex.cacheURL)
                active = work
            } catch { notice = error.localizedDescription }
        }
    }

    private func refresh() async {
        if let saved = try? WorkflowStore.config() { config = saved }
        state = WorkflowStore.state()
        online = WorkflowStore.disk(for: config) != nil
        serviceStatus = AppFiles.testing ? .enabled : service.status
        requests = WorkflowStore.queued()
        let path = AppFiles.testing || config.isConfigured ? config.dataPath : planningPath
        let identifier = config.volumeID
        let archivePath = config.diskHint + "/archief"
        let cache = ProjectIndex.cacheURL
        let archived = WorkflowStore.archiveIndex
        let mirror = WorkflowStore.diskIndex
        let oldDates = indexDates
        let first = initialLoad
        let result = await Task.detached(priority: .utility) {
            func changed(_ url: URL) -> (Date?, ProjectIndex?, Bool) {
                // URL resource values can retain the timestamp of the previous inode after an atomic replacement.
                let date = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
                let update = first || oldDates[url] != date
                return (date, update ? try? ProjectStore.read(ProjectIndex.self, from: url) : nil, update)
            }
            return (changed(cache), changed(archived), WorkflowStore.sessions(), changed(mirror), WorkflowStore.queued(in: WorkflowCommand.directory.appendingPathComponent("failed")))
        }.value
        guard !Task.isCancelled else { return }
        if result.0.2 {
            active = result.0.1.flatMap { $0.sourcePath == path && ($0.volumeID == nil || $0.volumeID == identifier) ? $0 : nil }
            indexDates[cache] = result.0.0
        }
        if result.1.2 {
            archive = result.1.1.flatMap { $0.volumeID == identifier || ($0.volumeID == nil && $0.sourcePath == archivePath) ? $0 : nil }
            indexDates[archived] = result.1.0
        }
        if result.3.2 {
            diskCatalog = result.3.1.flatMap { $0.volumeID == identifier ? $0 : nil }
            indexDates[mirror] = result.3.0
        }
        failed = result.4
        sessions = result.2
        if initialLoad {
            initialLoad = false
            if active == nil && !config.isConfigured && FileManager.default.fileExists(atPath: path) { scan() }
        }
        if panel == .settings { notificationStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus }
    }
}
