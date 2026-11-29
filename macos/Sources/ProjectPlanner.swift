import SwiftUI

struct ProjectPlanner: View {
    let active: ProjectIndex?
    let mirror: ProjectIndex?
    let archive: ProjectIndex?
    let config: WorkflowConfig
    let busy: Bool
    let online: Bool
    let requests: [WorkflowCommand]
    let enableArchive: () -> Void
    let confirm: (WorkflowCommand.Kind, [String]) -> Void

    private struct Row: Identifiable {
        let locations: ProjectLocations
        let depth: Int
        var id: String { locations.id }
        var name: String { locations.name }
        var work: ProjectFolder? { locations.work }
        var archive: ProjectFolder? { locations.archive }
    }

    @State private var library: ProjectLocations?
    @AppStorage(AppFiles.testing ? "testShowsArchive" : "showsArchive") private var showsArchive = true
    @State private var expanded: Set<String> = []
    @State private var focus: String?
    @State private var choices = ArchiveSelection()
    @State private var restores = ArchiveSelection()
    @State private var notice: String?
    @State private var readable = false

    private var workPath: String { active?.sourcePath ?? config.dataPath }
    private var archivePath: String { config.diskHint + "/archief" }
    private let tint = Color(red: 0.12, green: 0.47, blue: 0.45)

    private var rows: [Row] {
        var result: [Row] = []
        func add(_ folders: [ProjectLocations], depth: Int) {
            for folder in folders where shown(folder) {
                result.append(Row(locations: folder, depth: depth))
                if expanded.contains(folder.id) { add(folder.children, depth: depth + 1) }
            }
        }
        add(library?.children ?? [], depth: 0)
        return result
    }

    private func shown(_ folder: ProjectLocations) -> Bool {
        showsArchive || folder.work != nil || folder.disk != nil
    }

    var body: some View {
        let totals = active.map { ArchiveTotals(root: $0.root, selection: choices) }
        let restoreTotals = archive.map { ArchiveTotals(root: $0.root, selection: restores) }
        let visible = rows
        let selected = visible.first { $0.id == focus }
        let workFolder = selected == nil ? active?.root : selected?.work
        let archiveFolder = showsArchive ? (selected == nil ? archive?.root : selected?.archive) : nil
        let mirrorFolder = config.phase == .local ? (selected == nil ? mirror?.root : selected?.locations.disk) : nil
        return VStack(alignment: .leading, spacing: 12) {
            metrics(planned: totals?.bytes ?? 0, returning: restoreTotals?.bytes ?? 0)
            HStack {
                Toggle("Verberg gearchiveerde folders", isOn: Binding(
                    get: { !showsArchive },
                    set: { showsArchive = !$0 }
                ))
                .toggleStyle(.checkbox)
                .help("Vink aan om de archiefinhoud te verbergen. De werkmap blijft zichtbaar.")
                if config.phase == .local, let localScan = active?.scannedAt, let diskScan = mirror?.scannedAt {
                    Text((online ? "Vergeleken " : "SSD offline · laatst vergeleken ") + min(localScan, diskScan).formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let notice { Text(notice).font(.caption).foregroundStyle(.orange) }
                if config.archiveEnabled {
                    action(.archive, title: "Archiveer selectie", selection: choices)
                    if showsArchive && archive != nil { action(.restore, title: "Zet terug in werkmap", selection: restores) }
                } else if config.isConfigured && !choices.paths.isEmpty {
                    Button("Archiveren inschakelen", action: enableArchive).disabled(busy)
                } else { Label("Keuzes worden bewaard", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary) }
            }
            if config.archiveEnabled && !online && (!choices.paths.isEmpty || !restores.paths.isEmpty) && requests.isEmpty {
                Label("Koppel de SSD om de selectie uit te voeren, of bevestig de opdracht alvast voor later.",
                      systemImage: "externaldrive").font(.callout).foregroundStyle(.secondary)
            }
            HSplitView {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text("Map").frame(maxWidth: .infinity, alignment: .leading)
                        column("Totaal").help("Unieke bestanden op dit projectpad")
                        column("Lokaal").help("Bestanden in de actieve werkmap")
                        column("SSD").help("Actieve SSD-kopieën en archief samen")
                        column("Archief").help("Het gearchiveerde deel van de SSD")
                        Text("Archiveer").frame(width: 55)
                        if showsArchive && archive != nil { Text("Zet terug").frame(width: 55) }
                    }
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).frame(height: 34)
                    Divider()
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if visible.isEmpty {
                                Text(showsArchive ? "Geen mappen in de index" : "Geen actieve mappen")
                                    .font(.callout).foregroundStyle(.secondary).padding()
                            }
                            ForEach(visible) { row in
                                folderRow(row, totals: totals, restoreTotals: restoreTotals)
                                Divider().padding(.leading, 12)
                            }
                        }
                    }
                }
                .frame(minWidth: 600, idealWidth: 770)
                FolderFiles(folder: workFolder, source: workPath, available: online || config.phase == .local || !config.isConfigured,
                            mirrorFolder: mirrorFolder, mirrorSource: config.diskHint, archivedFolder: archiveFolder, archiveSource: archivePath, archiveAvailable: online)
                    .id((focus ?? "") + String(showsArchive) + String(online))
                    .frame(minWidth: 215, idealWidth: 300)
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .task(id: [active?.scannedAt, config.phase == .local ? mirror?.scannedAt : active?.scannedAt, archive?.scannedAt]) {
            let work = active?.root
            let disk = config.phase == .ssd ? work : mirror?.root
            let stored = archive?.root
            let merged = await Task.detached(priority: .utility) { ProjectLocations(work: work, disk: disk, archive: stored) }.value
            if !Task.isCancelled { library = merged }
        }
        .onAppear { reload() }
        .onChange(of: active?.scannedAt) { _ in reload() }
        .onChange(of: archive?.scannedAt) { _ in reload() }
        .onChange(of: requests.map(\.id)) { _ in reload() }
    }

    private func action(_ kind: WorkflowCommand.Kind, title: String, selection: ArchiveSelection) -> some View {
        let queued = requests.filter { $0.kind == kind }.flatMap(\.paths)
        let catalog = kind == .restore ? archive : active
        let roots = selection.roots.filter { path in
            var current = catalog?.root
            for component in path.split(separator: "/") {
                current = current?.children.first { $0.name == component }
            }
            guard current != nil else { return false }
            return !queued.contains { path == $0 || path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") }
        }
        return Button(title) { confirm(kind, roots.sorted()) }
            .disabled(busy || !readable || roots.isEmpty || workPath != config.dataPath)
    }

    private func metrics(planned: Int64, returning: Int64) -> some View {
        let remaining = active.map { max(0, $0.root.bytes - planned) + returning }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                metric("Totaal", library?.total)
                Divider().frame(height: 36)
                metric("Lokaal", active?.root.bytes)
                Divider().frame(height: 36)
                metric("SSD", config.phase == .local && mirror == nil ? nil : library?.diskBytes)
                Divider().frame(height: 36)
                metric("Archief", library.map { $0.archive?.bytes ?? 0 })
                Spacer()
                if let remaining {
                    VStack(alignment: .trailing, spacing: 6) {
                        Text((config.usesExampleFiles ? "Testdoel · onder " : "Doel · onder ") + config.limitText).font(.caption).foregroundStyle(.secondary)
                        if active?.root.incomplete == true { Text("Scan onvolledig") }
                        else if remaining < config.workLimit { Label("Doel bereikt", systemImage: "checkmark.circle").foregroundStyle(tint) }
                        else { Text("Nog ruim " + size(remaining - config.workLimit) + " kiezen") }
                    }.font(.callout.weight(.medium))
                }
            }
            if let remaining {
                Text("Naar archief: " + size(planned) + (returning > 0 ? "  ·  Terugzetten: " + size(returning) : "") + "  ·  Werkmap na selectie: " + size(remaining))
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 10)
            }
        }
        .padding(.vertical, 10).padding(.horizontal, 16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    private func metric(_ title: String, _ bytes: Int64?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(bytes.map(size) ?? "—").font(.system(size: 23, weight: .semibold, design: .rounded)).monospacedDigit()
        }.frame(minWidth: 130, alignment: .leading).padding(.horizontal, 10)
    }

    private func column(_ value: String) -> some View {
        Text(value).lineLimit(1).frame(width: 62, alignment: .trailing)
    }

    private func folderRow(_ row: Row, totals: ArchiveTotals?, restoreTotals: ArchiveTotals?) -> some View {
        let archivedOnly = row.work == nil && row.locations.disk == nil
        let diskOnly = row.work == nil && row.archive == nil
        let color: Color = archivedOnly ? .red : tint
        let incomplete = row.locations.incomplete
        let verifiedEqual = config.phase == .local && row.locations.comparison == .identical
        let recentlyChanged = row.work?.changedSinceScan == true || row.locations.disk?.changedSinceScan == true || row.archive?.changedSinceScan == true
        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    if !expanded.insert(row.id).inserted { expanded.remove(row.id) }
                } label: { Image(systemName: expanded.contains(row.id) ? "chevron.down" : "chevron.right")
                    .font(.caption).frame(width: 13) }
                    .buttonStyle(.plain).opacity(row.locations.children.contains(where: shown) ? 1 : 0).disabled(!row.locations.children.contains(where: shown))
                    .accessibilityLabel((expanded.contains(row.id) ? "Klap in: " : "Klap uit: ") + row.id)
                Button { focus = row.id } label: {
                    HStack(spacing: 6) {
                        Image(systemName: archivedOnly ? "archivebox.fill" : "folder.fill").foregroundStyle(color)
                        Text(row.name).foregroundStyle(archivedOnly ? Color.red : .primary).lineLimit(1).truncationMode(.middle)
                        if config.phase == .local && row.work != nil {
                            comparisonBadge(row.locations)
                        }
                        if recentlyChanged && !verifiedEqual {
                            Image(systemName: "circle.fill").font(.system(size: 6)).foregroundStyle(.blue)
                                .accessibilityLabel("Gewijzigd sinds vorige scan").help("Deze map of een submap is gewijzigd sinds de vorige scan.")
                        }
                        if diskOnly { Text("Op SSD").font(.caption2).foregroundStyle(.secondary) }
                        if showsArchive && row.archive != nil {
                            Text(archivedOnly ? "Archief" : "Deels in archief").font(.caption2)
                                .foregroundStyle(.red).lineLimit(1).fixedSize()
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.padding(.leading, CGFloat(min(row.depth, 8)) * 10)
            column((incomplete || (config.phase == .local && mirror == nil) ? "≥ " : "") + size(row.locations.total))
            column(size(row.work?.bytes ?? 0))
            column(config.phase == .local && mirror == nil ? "—" : size(row.locations.diskBytes))
            column(size(row.archive?.bytes ?? 0))
            selectionBox(row.work, restoring: false, counts: totals)
            if showsArchive && archive != nil { selectionBox(row.archive, restoring: true, counts: restoreTotals) }
        }
        .font(.callout).monospacedDigit().padding(.horizontal, 12).frame(height: 34)
        .background(focus == row.id ? color.opacity(0.14) : .clear)
    }

    @ViewBuilder private func selectionBox(_ folder: ProjectFolder?, restoring: Bool, counts: ArchiveTotals?) -> some View {
        if let folder {
            let plan = restoring ? restores : choices
            let inherited = plan.selectedParent(of: folder.id) != nil
            let checked = inherited || plan.paths.contains(folder.id)
            let queued = requests.contains { item in
                item.kind == (restoring ? .restore : .archive) && item.paths.contains {
                    folder.id == $0 || folder.id.hasPrefix($0 + "/") || $0.hasPrefix(folder.id + "/")
                }
            }
            MixedCheckbox(checked: checked, partial: !checked && counts?.partialPaths.contains(folder.id) == true,
                          enabled: readable && !inherited && !busy && !queued,
                          label: (restoring ? "Terugzetten: " : "Archiveren: ") + folder.id) { selected in
                save(folder.id, restoring: restoring, selected: selected)
            }.frame(width: 55)
        } else { Color.clear.frame(width: 55, height: 1) }
    }

    @ViewBuilder private func comparisonBadge(_ folder: ProjectLocations) -> some View {
        let result = mirror == nil ? ProjectLocations.Comparison.unknown : folder.comparison
        let label = result == .identical ? "Gelijk" : result == .unknown ? "Onbekend" : folder.disk == nil ? "Alleen lokaal" : "Verschilt"
        let symbol = result == .identical ? "checkmark.circle" : result == .unknown ? "questionmark.circle" : "circle.lefthalf.filled"
        Label(label, systemImage: symbol)
            .font(.caption2).foregroundStyle(result == .identical ? tint : Color.secondary)
            .lineLimit(1).fixedSize()
            .help((online ? "" : "Volgens de laatste SSD-scan. ") + (result == .identical ? "Bestandsinhoud, mappenstructuur, aanmaak- en wijzigingstijden komen overeen." : label))
    }

    private func size(_ bytes: Int64) -> String {
        if bytes == 0 { return "0 B" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)
    }

    private func reload() {
        do {
            let file = ArchiveSelection.fileURL(for: workPath)
            if let saved = try ProjectStore.read(ArchiveSelection.self, from: file) {
                choices = saved
            } else if !AppFiles.testing, let index = active {
                let initial = ["karen/Muziekschool", "karen/groene ezel", "karen/shirtsKV", "karen/photoshop",
                               "karen/Evelaer", "karen/bouwmedia", "karen/Heemskerk Festival", "archief1"]
                let existing = initial.filter { path in
                    var folder: ProjectFolder? = index.root
                    for part in path.split(separator: "/") { folder = folder?.children.first { $0.name == part } }
                    return folder != nil
                }
                choices = try ProjectStore.update(ArchiveSelection.self, at: file,
                    fallback: ArchiveSelection(paths: Set(existing))) { _ in }
            } else { choices = .init() }
            restores = try ProjectStore.read(ArchiveSelection.self, from: ArchiveSelection.fileURL(for: archiveKey, restoring: true)) ?? .init()
            readable = true
        } catch { readable = false; notice = error.localizedDescription }
    }

    private var archiveKey: String { config.volumeID + "|" + config.dataPath }

    private func save(_ path: String, restoring: Bool, selected: Bool) {
        do {
            let value = try ProjectStore.update(ArchiveSelection.self, at: ArchiveSelection.fileURL(
                for: restoring ? archiveKey : workPath, restoring: restoring), fallback: .init()) {
                    $0.set(path, selected: selected)
                }
            if restoring { restores = value } else { choices = value }
            notice = nil
        } catch { notice = error.localizedDescription }
    }
}

private struct MixedCheckbox: NSViewRepresentable {
    let checked: Bool
    let partial: Bool
    let enabled: Bool
    let label: String
    let changed: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(changed) }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(checkboxWithTitle: "", target: context.coordinator,
                              action: #selector(Coordinator.click(_:)))
        button.allowsMixedState = true
        button.setAccessibilityLabel(label)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.changed = changed
        context.coordinator.nextValue = !checked
        button.isEnabled = enabled
        button.state = partial ? .mixed : checked ? .on : .off
        button.contentTintColor = partial ? .secondaryLabelColor : .controlAccentColor
        button.setAccessibilityLabel(label)
    }

    final class Coordinator: NSObject {
        var changed: (Bool) -> Void
        var nextValue = true
        init(_ changed: @escaping (Bool) -> Void) { self.changed = changed }
        @objc func click(_ sender: NSButton) {
            changed(nextValue)
        }
    }
}
