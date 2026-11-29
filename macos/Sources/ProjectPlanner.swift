import AppKit
import SwiftUI

struct ProjectPlanner: View {
    let showOverview: Bool

    private struct Entry: Identifiable {
        let id: String
        let name: String
        let bytes: Int64?
        let folder: ProjectFolder?
        let depth: Int

        var incomplete: Bool { folder?.incomplete ?? (bytes == nil) }
        var isFolder: Bool { folder != nil }
    }

    @AppStorage("selectionSourcePath") private var workPath = AppFiles.source
    @State private var index: ProjectIndex?
    @State private var entries: [String: Entry] = [:]
    @State private var selection = ArchiveSelection()
    @State private var expanded: Set<String> = []
    @State private var selectedFolder: String?
    @State private var archivedBytes: [String: Int64] = [:]
    @State private var partialPaths: Set<String> = []
    @State private var loading = true
    @State private var scanning = false
    @State private var selectionReadable = true
    @State private var initializeChoices = false
    @State private var notice: String?
    @State private var archiveConfirmation = false
    @State private var workflowConfig = WorkflowConfig()
    @State private var workflowState = WorkflowState()
    @State private var lastIndexDate: Date?

    private let archiveTint = Color(red: 0.18, green: 0.57, blue: 0.54)
    private let sizeWidth: CGFloat = 82
    private let archiveWidth: CGFloat = 74

    private var rows: [Entry] {
        var result: [Entry] = []
        func add(_ folder: ProjectFolder) {
            for child in folder.children {
                if let entry = entries[child.id] { result.append(entry) }
                if expanded.contains(child.id) { add(child) }
            }

        }
        if let index { add(index.root) }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            summary
            goal
            if showOverview {
                overview
            } else {
                HSplitView {
                    contents.frame(minWidth: 600, idealWidth: 700)
                    FolderFiles(folder: selectedFolder.flatMap { entries[$0]?.folder } ?? index?.root,
                                source: workPath)
                        .id((selectedFolder ?? "") + workPath)
                        .frame(minWidth: 250, idealWidth: 300)
                }
            }
            bottomBar
        }
        .padding(24)
        .frame(minWidth: 930, minHeight: 400)
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: workPath) { await load(sourcePath: workPath) }
        .task {
            while !Task.isCancelled {
                if let config = try? WorkflowStore.config() { workflowConfig = config }
                workflowState = WorkflowStore.state()
                if !loading && !scanning,
                   let latest = try? ProjectStore.read(ArchiveSelection.self, from: ArchiveSelection.fileURL(for: workPath)),
                   latest != selection {
                    selection = latest
                    recalculate()
                }
                let date = (try? ProjectIndex.cacheURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if date != lastIndexDate && !loading && !scanning {
                    lastIndexDate = date
                    let current = await Task.detached(priority: .utility) {
                        try? ProjectStore.read(ProjectIndex.self, from: ProjectIndex.cacheURL)
                    }.value
                    if let current, current.sourcePath == workPath { apply(current) }
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .alert("Archiveer de gemarkeerde mappen?", isPresented: $archiveConfirmation) {
            Button("Annuleer", role: .cancel) {}
            Button("Archiveer selectie") {
                do {
                    let paths = selection.roots.filter { entries[$0]?.folder != nil && $0 != "archief" }
                    try WorkflowStore.enqueue(.archive, paths: Array(paths))
                    notice = "De archiefopdracht staat in de wachtrij."
                } catch { notice = error.localizedDescription }
            }
        } message: {
            Text(workflowConfig.phase == .ssd ?
                 "Sluit de geselecteerde projecten. De app verplaatst de mappen binnen de SSD naar archief." :
                 "Sluit de geselecteerde projecten. Na een gecontroleerde SSD-kopie ruimt de app de lokale kopie op.")
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "archivebox.fill")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(archiveTint)
                .frame(width: 44, height: 44)
                .background(archiveTint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(showOverview ? "Karens bestanden" : "Wat kan naar het archief?").font(.system(size: 25, weight: .semibold))
                Text((workPath as NSString).abbreviatingWithTildeInPath)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(workPath)
            }
            Spacer(minLength: 8)
            if loading || scanning { ProgressView().controlSize(.small) }
            Button("Kies SSD-map…", action: chooseSource)
                .disabled(loading || scanning)
            Button {
                let source = workPath
                Task { await scan(sourcePath: source) }
            } label: {
                Label(index == nil ? "Scan SSD" : "Scan opnieuw", systemImage: "arrow.clockwise")
            }
            .controlSize(.large)
            .disabled(loading || scanning)
        }
    }

    private var summary: some View {
        let planned = index.map { archivedBytes[$0.root.id] ?? 0 } ?? 0
        let remaining = index.map { max(0, $0.root.bytes - planned) }
        return HStack(spacing: 12) {
            metric(workflowConfig.phase == .local ? "Data in werkmap" : "Data op SSD", bytes: index?.root.bytes, symbol: "folder", tint: .primary)
            metric("Kan naar archief", bytes: index == nil ? nil : planned, symbol: "archivebox", tint: archiveTint)
            metric("Blijft voor werk over", bytes: remaining, symbol: "internaldrive", tint: .primary)
        }
        .accessibilityElement(children: .contain)
    }

    private func metric(_ title: String, bytes: Int64?, symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(title, systemImage: symbol)
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
            Text(bytes.map(size) ?? "—")
                .font(.system(size: 25, weight: .semibold))
                .monospacedDigit().foregroundStyle(tint)
                .lineLimit(1).minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(PanelBackground())
    }

    private var contents: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Naam").frame(maxWidth: .infinity, alignment: .leading)
                Text("Totaal").frame(width: sizeWidth, alignment: .trailing)
                Text("Naar archief").frame(width: sizeWidth, alignment: .trailing)
                Text("In werkmap").frame(width: sizeWidth, alignment: .trailing)
                Text("Kan naar archief").frame(width: archiveWidth)
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 16).frame(height: 35)
            Divider()
            if rows.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "folder").font(.system(size: 25, weight: .light))
                    Text(loading || scanning ? "Werkmap laden…" :
                        index == nil ? "Geen werkmapindex beschikbaar" : "De werkmap is leeg")
                        .font(.callout)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { entry in
                            entryRow(entry)
                            Divider().padding(.horizontal, 16)
                        }
                    }
                }
            }
        }
        .background(PanelBackground())
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func entryRow(_ entry: Entry) -> some View {
        let inherited = selection.selectedParent(of: entry.id)
        let checked = inherited != nil || selection.paths.contains(entry.id)
        let isPartial = !checked && partialPaths.contains(entry.id)
        let amount = archivedBytes[entry.id] ?? 0
        return HStack(spacing: 12) {
            HStack(spacing: 7) {
                if let folder = entry.folder, !folder.children.isEmpty {
                    Button {
                        if !expanded.insert(entry.id).inserted { expanded.remove(entry.id) }
                    } label: {
                        Image(systemName: expanded.contains(entry.id) ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary).frame(width: 14)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel((expanded.contains(entry.id) ? "Klap in: " : "Klap uit: ") + entry.name)
                } else {
                    Color.clear.frame(width: 14, height: 1)
                }
                Button {
                    selectedFolder = entry.id
                } label: {
                    nameLabel(entry)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Bestanden in " + entry.name)

            }
            .padding(.leading, CGFloat(min(entry.depth, 10)) * 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(entry.id)
            Text(entry.bytes.map { (entry.incomplete ? "≥ " : "") + size($0) } ?? "—")
                .monospacedDigit().foregroundStyle(.secondary)
                .frame(width: sizeWidth, alignment: .trailing)
            Text(size(amount)).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: sizeWidth, alignment: .trailing)
            Text(entry.bytes.map { size(max(0, $0 - amount)) } ?? "—")
                .monospacedDigit().foregroundStyle(.secondary)
                .frame(width: sizeWidth, alignment: .trailing)
            MixedCheckbox(checked: checked, partial: isPartial,
                          enabled: inherited == nil && selectionReadable && !loading && !scanning && !workflowState.busy,
                          label: "Kan naar archief: " + entry.id) { value in
                save(entry.id, selected: value)
            }
            .help(inherited.map { "Inbegrepen via " + $0 } ??
                  (isPartial ? "Er zijn submappen geselecteerd" : "Neem op in het archiefplan"))
            .frame(width: archiveWidth)
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .frame(height: 34)
        .background(selectedFolder == entry.id ? Color.accentColor.opacity(0.12) : checked ? archiveTint.opacity(0.08) : Color.clear)
    }

    private func nameLabel(_ entry: Entry) -> some View {
        HStack(spacing: 7) {
            Image(systemName: entry.isFolder ? "folder.fill" : "doc")
                .foregroundStyle(entry.isFolder ? archiveTint : .secondary)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(entry.name).lineLimit(1).truncationMode(.middle)
        }
    }

    private var goal: some View {
        let remaining = max(0, (index?.root.bytes ?? 0) - (archivedBytes[""] ?? 0))
        let complete = index != nil && index?.root.incomplete == false
        return HStack {
            if index == nil {
                Text("Scan de SSD om de ruimteverdeling te zien.")
            } else if !complete {
                Text("Scan onvolledig · doel nog niet te bepalen")
            } else if remaining < 600_000_000_000 {
                Label("Doel bereikt · " + size(600_000_000_000 - remaining) + " onder de grens",
                      systemImage: "checkmark.circle.fill")
            } else {
                Text("Kies nog meer dan " + size(remaining - 600_000_000_000) + " voor archief")
            }
            Spacer()
            Text("Doel: minder dan 600 GB").foregroundStyle(.secondary)
        }
        .font(.callout)
        .foregroundStyle(complete && remaining < 600_000_000_000 ? archiveTint : .secondary)
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 0) {
            serviceRow("SSD · data",
                       detail: workflowConfig.isConfigured ? workflowConfig.diskHint : workPath,
                       status: workflowConfig.isConfigured ?
                         (WorkflowStore.disk(for: workflowConfig) == nil ? "Niet bereikbaar" : "Beschikbaar") :
                         (sourceAvailable ? "Bronmap bereikbaar" : "Niet bereikbaar"))
            if workflowConfig.phase == .local {
                Divider()
                serviceRow("SSD-synchronisatie", detail: workflowState.phase,
                           status: "\(workflowState.pendingFiles) onderdelen · \(size(workflowState.pendingBytes)) achterstand")
                Text("Laatste geslaagde sync: " + (workflowState.lastSuccess?.formatted(date: .abbreviated, time: .shortened) ?? "onbekend"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            serviceRow("Backblaze", detail: "Laatste geslaagde back-up en achterstand", status: "Status onbekend · koppeling volgt")
            Divider()
            serviceRow("Syncthing · Robberts MacBook", detail: "Verbinding en voortgang", status: "Status onbekend · koppeling volgt")
            Spacer(minLength: 12)
        }
        .padding(18)
        .background(PanelBackground())
    }

    private func serviceRow(_ title: String, detail: String, status: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(status).font(.callout).foregroundStyle(.secondary)
        }
        .padding(.vertical, 16)
    }

    private var sourceAvailable: Bool {
        FileManager.default.fileExists(atPath: workPath)
    }

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label("Archiefkeuzes worden automatisch bewaard", systemImage: "checkmark.circle")
                Spacer()
                if let index {
                    Text("Scan \(index.scannedAt.formatted(date: .abbreviated, time: .shortened))")
                }
            }
            if workflowConfig.archiveEnabled {
                Button("Archiveer gemarkeerde mappen…") { archiveConfirmation = true }
                    .disabled(workflowState.busy || !workflowConfig.isConfigured || selection.roots.isEmpty)
            }
            Text(AppFiles.buildDescription)
            if !sourceAvailable && index != nil {
                Text("Bronmap niet bereikbaar · opgeslagen index wordt getoond").foregroundStyle(.orange)
            }
            if let index, index.skippedEntries > 0 {
                Text("Onvolledige groottes · \(index.skippedEntries) onderdelen overgeslagen")
                    .foregroundStyle(.orange)
            }
            if let notice { Text(notice).foregroundStyle(.orange).textSelection(.enabled) }
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private func chooseSource() {
        let panel = NSOpenPanel()
        panel.title = "Kies de SSD-map om archiefkeuzes te maken"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = URL(fileURLWithPath: workPath)
        if panel.runModal() == .OK, let url = panel.url { workPath = url.path }
    }

    private func size(_ bytes: Int64) -> String {
        let gigabytes = Double(bytes) / 1_000_000_000
        if bytes == 0 || gigabytes >= 0.01 {
            return gigabytes.formatted(.number.precision(.fractionLength(0...2))) + " GB"
        }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func path(parent: String, name: String) -> String {
        parent.isEmpty ? name : parent + "/" + name
    }

    private func load(sourcePath: String) async {
        loading = true
        scanning = false
        index = nil
        entries = [:]
        archivedBytes = [:]
        partialPaths = []
        expanded = []
        selectedFolder = nil
        notice = nil
        do {
            let saved = try ProjectStore.read(ArchiveSelection.self, from: ArchiveSelection.fileURL(for: sourcePath))
            initializeChoices = saved == nil
            selection = saved ?? .init()
            selectionReadable = true
        } catch {
            selection = .init()
            initializeChoices = false
            selectionReadable = false
            notice = "De opgeslagen planning kon niet worden gelezen."
        }
        let cached = await Task.detached(priority: .utility) {
            try? ProjectStore.read(ProjectIndex.self, from: ProjectIndex.cacheURL)
        }.value
        guard !Task.isCancelled, sourcePath == workPath else { return }
        loading = false
        if let cached, cached.sourcePath == sourcePath {
            apply(cached)
        } else {
            await scan(sourcePath: sourcePath)
        }
    }

    private func scan(sourcePath: String) async {
        scanning = true
        if selectionReadable { notice = nil }
        defer { if sourcePath == workPath { scanning = false } }
        do {
            let task = Task.detached(priority: .utility) {
                let excludes: Set<String> = (try? WorkflowStore.config().archiveEnabled) == true ? ["archief"] : []
                return try ProjectIndex.scan(source: URL(fileURLWithPath: sourcePath, isDirectory: true), excluding: excludes)
            }
            let catalog = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard !Task.isCancelled, sourcePath == workPath else { return }
            apply(catalog)
            do {
                try ProjectStore.write(catalog, to: ProjectIndex.cacheURL)
            } catch {
                notice = "De werkmap is gescand. Het opslaan van de index is mislukt: \(error.localizedDescription)"
            }
        } catch is CancellationError {
            return
        } catch {
            if sourcePath == workPath { notice = "Scan mislukt: \(error.localizedDescription)" }
        }
    }

    private func apply(_ catalog: ProjectIndex) {
        var lookup: [String: Entry] = [:]
        func collect(_ folder: ProjectFolder, depth: Int) {
            for child in folder.children {
                lookup[child.id] = Entry(id: child.id, name: child.name, bytes: child.bytes, folder: child, depth: depth)
                collect(child, depth: depth + 1)
            }
            for file in folder.files {
                let id = path(parent: folder.id, name: file.name)
                lookup[id] = Entry(id: id, name: file.name, bytes: file.bytes, folder: nil, depth: depth)
            }
        }
        collect(catalog.root, depth: 0)
        entries = lookup
        index = catalog
        if let selectedFolder, lookup[selectedFolder] == nil { self.selectedFolder = nil }
        if initializeChoices && selectionReadable {
            let previewChoices: Set<String> = [
                "karen/Muziekschool", "karen/groene ezel", "karen/shirtsKV",
                "karen/photoshop", "karen/Evelaer", "karen/bouwmedia",
                "karen/Heemskerk Festival", "archief1"
            ]
            let initial = ArchiveSelection(paths: previewChoices.intersection(lookup.keys))
            do {
                try ProjectStore.write(initial, to: ArchiveSelection.fileURL(for: workPath))
                selection = initial
                initializeChoices = false
            } catch {
                notice = "De beginselectie kon niet worden opgeslagen: \(error.localizedDescription)"
            }
        }
        recalculate()
    }

    private func recalculate() {
        guard let index else { return }
        let totals = ArchiveTotals(root: index.root, selection: selection)
        archivedBytes = totals.bytesByPath
        partialPaths = totals.partialPaths
    }

    private func save(_ path: String, selected: Bool) {
        do {
            selection = try ProjectStore.update(ArchiveSelection.self, at: ArchiveSelection.fileURL(for: workPath),
                                                fallback: ArchiveSelection()) {
                $0.set(path, selected: selected)
            }
            recalculate()
            notice = nil
        } catch {
            notice = "De keuze kon niet worden opgeslagen: \(error.localizedDescription)"
        }
    }
}

private struct PanelBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.4))
                    .allowsHitTesting(false)
            }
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
