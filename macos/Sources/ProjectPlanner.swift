import SwiftUI

struct ProjectPlanner: View {
    let active: ProjectIndex?
    let archive: ProjectIndex?
    let config: WorkflowConfig
    let busy: Bool
    let online: Bool
    let requests: [WorkflowCommand]
    let confirm: (WorkflowCommand.Kind, [String]) -> Void

    private enum Filter: String, CaseIterable { case active = "Werkmap", archive = "Archief", all = "Alles" }
    private struct Row: Identifiable {
        let folder: ProjectFolder
        let depth: Int
        let archived: Bool
        var id: String { (archived ? "archive/" : "active/") + folder.id }
    }

    @State private var filter = Filter.active
    @State private var expanded: Set<String> = []
    @State private var focus: Row?
    @State private var choices = ArchiveSelection()
    @State private var restores = ArchiveSelection()
    @State private var totals: ArchiveTotals?
    @State private var restoreTotals: ArchiveTotals?
    @State private var notice: String?
    @State private var readable = false

    private var workPath: String { active?.sourcePath ?? config.dataPath }
    private var archivePath: String { config.diskHint + "/archief" }
    private let tint = Color(red: 0.12, green: 0.47, blue: 0.45)

    private func rows(_ index: ProjectIndex?, archived: Bool) -> [Row] {
        var result: [Row] = []
        func add(_ folders: [ProjectFolder], depth: Int) {
            for folder in folders {
                let row = Row(folder: folder, depth: depth, archived: archived)
                result.append(row)
                if expanded.contains(row.id) { add(folder.children, depth: depth + 1) }
            }
        }
        add(index?.root.children ?? [], depth: 0)
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            metrics
            HStack {
                Picker("Toon mappen", selection: $filter) {
                    ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(width: 240)
                Spacer()
                if let notice { Text(notice).font(.caption).foregroundStyle(.orange) }
                if config.archiveEnabled {
                    if filter != .archive { action(.archive, title: "Archiveer selectie", selection: choices) }
                    if filter != .active { action(.restore, title: "Zet terug in werkmap", selection: restores) }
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
                        column("Totaal"); column("Naar archief"); column("In werkmap")
                        Text("Selectie").frame(width: 48)
                    }
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).frame(height: 34)
                    Divider()
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if filter != .archive { section(active, archived: false) }
                            if filter != .active { section(archive, archived: true) }
                        }
                    }
                }
                .frame(minWidth: 510, idealWidth: 660)
                FolderFiles(folder: focus?.folder ?? (filter == .archive ? archive?.root : active?.root),
                            source: (focus?.archived ?? (filter == .archive)) ? archivePath : workPath,
                            available: online || (!(focus?.archived ?? (filter == .archive)) && (config.phase == .local || !config.isConfigured)))
                    .id((focus?.id ?? filter.rawValue) + String(online))
                    .frame(minWidth: 215, idealWidth: 300)
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .onAppear { reload() }
        .onChange(of: active?.scannedAt) { _ in reload(); focus = nil }
        .onChange(of: archive?.scannedAt) { _ in reload(); focus = nil }
        .onChange(of: requests.map(\.id)) { _ in reload() }
        .onChange(of: filter) { _ in focus = nil }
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

    private var metrics: some View {
        let planned = totals?.bytesByPath[""] ?? 0
        let remaining = active.map { max(0, $0.root.bytes - planned) }
        return HStack(spacing: 0) {
            metric("Huidige werkmap", active?.root.bytes)
            Divider().frame(height: 36)
            metric("Naar archief", active == nil ? nil : planned)
            Divider().frame(height: 36)
            metric("Na archiveren", remaining)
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
        .padding(.vertical, 12).padding(.horizontal, 16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    private func metric(_ title: String, _ bytes: Int64?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(bytes.map(size) ?? "—").font(.system(size: 23, weight: .semibold, design: .rounded)).monospacedDigit()
        }.frame(minWidth: 130, alignment: .leading).padding(.horizontal, 10)
    }

    private func column(_ value: String) -> some View {
        Text(value).lineLimit(1).frame(width: 74, alignment: .trailing)
    }

    @ViewBuilder private func section(_ index: ProjectIndex?, archived: Bool) -> some View {
        if filter == .all, let folder = index?.root {
            Button(archived ? "Archief" : "Werkmap") { focus = Row(folder: folder, depth: 0, archived: archived) }
                .buttonStyle(.plain).font(.headline).padding(10)
        }
        if index?.root.children.isEmpty != false {
            Text(archived ? (online ? "Geen archiefmappen in de index" : "Geen opgeslagen archiefmappen") :
                    (active == nil ? "Nog geen index beschikbaar" : "Geen submappen"))
                .font(.callout).foregroundStyle(.secondary).padding()
        }
        ForEach(rows(index, archived: archived)) { row in
            folderRow(row)
            Divider().padding(.leading, 12)
        }
    }

    private func folderRow(_ row: Row) -> some View {
        let folder = row.folder
        let plan = row.archived ? restores : choices
        let inherited = plan.selectedParent(of: folder.id) != nil
        let checked = inherited || plan.paths.contains(folder.id)
        let isQueued = requests.contains { item in
            item.kind == (row.archived ? .restore : .archive) && item.paths.contains {
                folder.id == $0 || folder.id.hasPrefix($0 + "/") || $0.hasPrefix(folder.id + "/")
            }
        }
        let counts = row.archived ? restoreTotals : totals
        let planned = counts?.bytesByPath[folder.id] ?? 0
        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    if !expanded.insert(row.id).inserted { expanded.remove(row.id) }
                } label: { Image(systemName: expanded.contains(row.id) ? "chevron.down" : "chevron.right")
                    .font(.caption).frame(width: 13) }
                    .buttonStyle(.plain).opacity(folder.children.isEmpty ? 0 : 1).disabled(folder.children.isEmpty)
                Button { focus = row } label: {
                    HStack(spacing: 6) {
                        Image(systemName: row.archived ? "archivebox.fill" : "folder.fill").foregroundStyle(tint)
                        Text(folder.name).lineLimit(1).truncationMode(.middle)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.padding(.leading, CGFloat(min(row.depth, 8)) * 10)
            column((folder.incomplete ? "≥ " : "") + size(folder.bytes))
            column(row.archived ? "—" : size(planned))
            column(row.archived ? size(planned) : size(max(0, folder.bytes - planned)))
            MixedCheckbox(checked: checked, partial: !checked && counts?.partialPaths.contains(folder.id) == true,
                          enabled: readable && !inherited && !busy && !isQueued,
                          label: (row.archived ? "Terugzetten: " : "Archiveren: ") + folder.id) { selected in
                save(row, selected: selected)
            }.frame(width: 48)
        }
        .font(.callout).monospacedDigit().padding(.horizontal, 12).frame(height: 34)
        .background(focus?.id == row.id ? tint.opacity(0.15) : checked ? tint.opacity(0.06) : .clear)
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
            recalculate()
        } catch { readable = false; notice = error.localizedDescription }
    }

    private var archiveKey: String { config.volumeID + "|" + config.dataPath }

    private func recalculate() {
        totals = active.map { ArchiveTotals(root: $0.root, selection: choices) }
        restoreTotals = archive.map { ArchiveTotals(root: $0.root, selection: restores) }
    }

    private func save(_ row: Row, selected: Bool) {
        do {
            let value = try ProjectStore.update(ArchiveSelection.self, at: ArchiveSelection.fileURL(
                for: row.archived ? archiveKey : workPath, restoring: row.archived), fallback: .init()) {
                    $0.set(row.folder.id, selected: selected)
                }
            if row.archived { restores = value } else { choices = value }
            recalculate()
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
