import AppKit
import ServiceManagement
import SwiftUI

struct WorkflowView: View {
    private struct Row: Identifiable {
        let folder: ProjectFolder
        let depth: Int
        let archived: Bool
        var id: String { (archived ? "archive/" : "active/") + folder.id }
    }

    @State private var config = WorkflowConfig()
    @State private var state = WorkflowState()
    @State private var active: ProjectIndex?
    @State private var archive: ProjectIndex?
    @State private var sessions: [WorkflowSession] = []
    @State private var selectedSession: UUID?
    @State private var selectedPaths: Set<String> = []
    @State private var expanded: Set<String> = []
    @State private var filter = "active"
    @State private var tab = "files"
    @State private var notice: String?
    @State private var confirmation: WorkflowCommand.Kind?
    @State private var serviceStatus = SMAppService.Status.notRegistered
    @State private var indexDates: [String: Date] = [:]

    private var service: SMAppService {
        .agent(plistName: "nl.robbertvdzon.werkmapbackup.workflow.plist")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Archief beheren").font(.title2.bold())
                    Text(config.phase == .ssd ? "Fase 1 · Werken op de SSD" : "Fase 2 · Werken vanaf de interne schijf")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Weergave", selection: $tab) {
                    Text("Mappen").tag("files")
                    Text("Activiteit").tag("activity")
                    Text("Instellingen").tag("settings")
                }
                .pickerStyle(.segmented).frame(width: 300)
            }
            status
            if tab == "settings" {
                settings
            } else if tab == "activity" {
                activity
            } else {
                files
            }
            if let notice { Text(notice).font(.callout).foregroundStyle(.orange).textSelection(.enabled) }
            Text(AppFiles.buildDescription).font(.caption).foregroundStyle(.secondary)
        }
        .padding(24)
        .task {
            while !Task.isCancelled {
                await refresh()
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .alert("Bewerking bevestigen", isPresented: Binding(
            get: { confirmation != nil },
            set: { if !$0 { confirmation = nil } }
        )) {
            Button("Annuleer", role: .cancel) { confirmation = nil }
            Button(confirmation == .migrate ? "Start migratie" : confirmation == .restore ? "Herstel selectie" : "Archiveer selectie") {
                guard let action = confirmation else { return }
                confirmation = nil
                start(action)
            }
        } message: {
            Text(confirmationMessage)
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if state.busy { ProgressView().controlSize(.small) }
                Text(state.phase).font(.headline)
                Spacer()
                Text(WorkflowStore.disk(for: config) == nil ? "SSD niet beschikbaar" : "SSD aangesloten")
                    .foregroundStyle(.secondary)
            }
            if !state.detail.isEmpty { Text(state.detail).font(.callout).textSelection(.enabled) }
            if state.busy && state.totalFiles > 0 {
                ProgressView(value: Double(state.doneFiles), total: Double(state.totalFiles))
                Text("\(state.doneFiles) van \(state.totalFiles) onderdelen").font(.caption)
            }
            HStack {
                Text("Nog naar SSD: \(state.pendingFiles) onderdelen · \(size(state.pendingBytes))")
                Spacer()
                Text("Laatste geslaagde sync: " + (state.lastSuccess?.formatted(date: .abbreviated, time: .shortened) ?? "onbekend"))
            }
            .font(.caption).foregroundStyle(.secondary)
            if serviceStatus != .enabled {
                Button(serviceStatus == .requiresApproval ? "Keur achtergrondproces goed" : "Start achtergrondproces") { activate() }
                    .disabled(!config.isConfigured)
            } else if Date().timeIntervalSince(state.heartbeat) > 180 {
                Text("Het achtergrondproces heeft langer dan drie minuten geen status gemeld. Bekijk Activiteit.")
                    .font(.caption).foregroundStyle(.orange)
                Button("Herstart achtergrondproces") {
                    do {
                        try service.unregister()
                        try service.register()
                        serviceStatus = service.status
                    } catch { notice = error.localizedDescription }
                }
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    private var settings: some View {
        Form {
            LabeledContent("SSD", value: config.diskHint.isEmpty ? "Nog niet gekozen" : config.diskHint)
            Button("Kies SSD…") { chooseDisk() }.disabled(state.busy)
            LabeledContent("Actieve data", value: config.dataPath)
            LabeledContent("SSD-toegang na migratie", value: config.aliasPath)
            Toggle("Archiveren inschakelen", isOn: Binding(
                get: { config.archiveEnabled },
                set: { enabled in
                    var changed = config
                    changed.archiveEnabled = enabled
                    saveConfig(changed)
                }
            ))
            .disabled(state.busy || !config.isConfigured)
            Text("Selecties worden pas uitgevoerd via Archiveer selectie. Sluit de geselecteerde projecten vóór archiveren, herstellen of de migratie.")
                .font(.caption).foregroundStyle(.secondary)
            if config.phase == .ssd {
                Button("Overgang naar lokaal werken…") { confirmation = .migrate }
                    .disabled(state.busy || !config.archiveEnabled || serviceStatus != .enabled)
                Text("De app maakt ~/externeSSD als koppeling naar de SSD en vervangt de huidige ~/data-koppeling door een gecontroleerde lokale kopie. Minder dan 600 GB en voldoende interne ruimte zijn vereist.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if config.phase == .local {
                Text("Iedere minuut controleren op wijzigingen. Na een minuut rust synchroniseren, bij voortdurend werken uiterlijk iedere vijf minuten. De SSD wordt aan de volume-ID herkend.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("Stop achtergrondproces") {
                do { try service.unregister(); serviceStatus = service.status }
                catch { notice = error.localizedDescription }
            }
            .disabled(state.busy || serviceStatus == .notRegistered)
        }
        .formStyle(.grouped)
    }

    private var files: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Toon", selection: $filter) {
                    Text("Werkdata").tag("active")
                    Text("Archief").tag("archive")
                    Text("Alles").tag("all")
                }
                .pickerStyle(.segmented).frame(width: 320)
                .onChange(of: filter) { _ in selectedPaths = [] }
                Spacer()
                Button("Index vernieuwen") { enqueue(.scan) }.disabled(state.busy || serviceStatus != .enabled)
                if config.phase == .local {
                    Button("Synchroniseer nu") { enqueue(.sync) }.disabled(state.busy || serviceStatus != .enabled)
                }
            }
            List {
                ForEach(rows) { row in
                    HStack(spacing: 9) {
                        if !row.folder.children.isEmpty {
                            Button {
                                if !expanded.insert(row.id).inserted { expanded.remove(row.id) }
                            } label: {
                                Image(systemName: expanded.contains(row.id) ? "chevron.down" : "chevron.right")
                                    .font(.caption).frame(width: 14)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Color.clear.frame(width: 14)
                        }
                        Toggle(row.folder.name, isOn: Binding(
                            get: { selectedPaths.contains(row.id) },
                            set: { checked in
                                if checked { selectedPaths.insert(row.id) } else { selectedPaths.remove(row.id) }
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .disabled(state.busy)
                        Spacer()
                        Text(row.archived ? "Archief" : "Werkdata").font(.caption).foregroundStyle(.secondary)
                        Text(size(row.folder.bytes)).monospacedDigit().frame(width: 95, alignment: .trailing)
                    }
                    .padding(.leading, CGFloat(min(row.depth, 10)) * 12)
                    .help(row.folder.id)
                }
            }
            .listStyle(.inset)
            HStack {
                Button("Archiveer selectie…") { confirmation = .archive }
                    .disabled(!canArchive)
                Button("Herstel selectie…") { confirmation = .restore }
                    .disabled(!canRestore)
                Spacer()
                Text("De index blijft beschikbaar zonder SSD.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var rows: [Row] {
        var result: [Row] = []
        func add(_ items: [ProjectFolder], depth: Int, archived: Bool) {
            for folder in items where archived || folder.id != "archief" {
                let row = Row(folder: folder, depth: depth, archived: archived)
                result.append(row)
                if expanded.contains(row.id) { add(folder.children, depth: depth + 1, archived: archived) }
            }
        }
        if filter != "archive" { add(active?.root.children ?? [], depth: 0, archived: false) }
        if filter != "active" { add(archive?.root.children ?? [], depth: 0, archived: true) }
        return result
    }

    private var canArchive: Bool {
        !state.busy && config.archiveEnabled && serviceStatus == .enabled &&
            !selectedPaths.isEmpty && selectedPaths.allSatisfy { $0.hasPrefix("active/") }
    }

    private var canRestore: Bool {
        !state.busy && config.archiveEnabled && serviceStatus == .enabled &&
            !selectedPaths.isEmpty && selectedPaths.allSatisfy { $0.hasPrefix("archive/") }
    }

    private var confirmationMessage: String {
        if confirmation == .migrate {
            return "Sluit alle projecten. De app kopieert de actieve SSD-data naar de interne schijf, controleert de inhoud en schakelt daarna ~/data om. De archiefmap blijft op de SSD."
        }
        if confirmation == .restore {
            return "Sluit de gekozen projecten. De SSD-mappen worden teruggezet naar hun actieve paden en bij lokaal werken ook naar de interne schijf gekopieerd."
        }
        return config.phase == .ssd ?
            "Sluit de gekozen projecten. De geselecteerde mappen worden op hetzelfde SSD-volume naar archief verplaatst." :
            "Sluit de gekozen projecten. Na bijwerken en inhoudscontrole verhuist de SSD-kopie naar archief en ruimt de app de gecontroleerde lokale kopie op."
    }

    private var activity: some View {
        HSplitView {
            List(selection: $selectedSession) {
                ForEach(sessions) { session in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.action + " · " + session.result)
                        Text(session.started.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                    }.tag(session.id)
                }
            }
            .frame(minWidth: 220, idealWidth: 280)
            if let session = sessions.first(where: { $0.id == selectedSession }) ?? sessions.first {
                VStack(alignment: .leading, spacing: 8) {
                    Text(session.action + " · " + session.result).font(.headline)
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

    private func start(_ kind: WorkflowCommand.Kind) {
        let prefix = kind == .restore ? "archive/" : "active/"
        let paths = selectedPaths.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        if enqueue(kind, paths: paths) { selectedPaths = [] }
    }

    @discardableResult
    private func enqueue(_ kind: WorkflowCommand.Kind, paths: [String] = []) -> Bool {
        do {
            try WorkflowStore.enqueue(kind, paths: paths)
            notice = "Opdracht staat in de wachtrij."
            return true
        } catch {
            notice = error.localizedDescription
            return false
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
            var updated = config
            updated.volumeID = id
            updated.diskHint = disk.path
            saveConfig(updated)
        } catch { notice = error.localizedDescription }
    }

    private func saveConfig(_ value: WorkflowConfig) {
        do {
            try WorkflowStore.save(value)
            config = try WorkflowStore.config()
            notice = "Instellingen opgeslagen."
        } catch { notice = error.localizedDescription }
    }

    private func activate() {
        do {
            if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            else { try service.register() }
            serviceStatus = service.status
        } catch { notice = error.localizedDescription }
    }

    private func size(_ bytes: Int64) -> String {
        (Double(bytes) / 1_000_000_000).formatted(.number.precision(.fractionLength(0...2))) + " GB"
    }

    private func refresh() async {
        let newState = WorkflowStore.state()
        state = newState
        if let saved = try? WorkflowStore.config() { config = saved }
        serviceStatus = service.status
        let activeDate = (try? WorkflowStore.activeIndex.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let archiveDate = (try? WorkflowStore.archiveIndex.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let needsActive = activeDate != indexDates["active"]
        let needsArchive = archiveDate != indexDates["archive"]
        let result = await Task.detached(priority: .utility) {
            let active = needsActive ? try? ProjectStore.read(ProjectIndex.self, from: WorkflowStore.activeIndex) : nil
            let archive = needsArchive ? try? ProjectStore.read(ProjectIndex.self, from: WorkflowStore.archiveIndex) : nil
            return (active, archive, WorkflowStore.sessions())
        }.value
        if needsActive { active = result.0; indexDates["active"] = activeDate }
        if needsArchive { archive = result.1; indexDates["archive"] = archiveDate }
        sessions = result.2
    }
}
