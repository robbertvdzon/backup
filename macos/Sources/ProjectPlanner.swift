import AppKit
import SwiftUI

struct ProjectPlanner: View {
    private struct Entry: Identifiable {
        let id: String
        let name: String
        let bytes: Int64?
        let folder: ProjectFolder?
        let depth: Int

        var incomplete: Bool { folder?.incomplete ?? (bytes == nil) }
        var isFolder: Bool { folder != nil }
        var expandable: Bool { folder.map { !$0.children.isEmpty || !$0.files.isEmpty } ?? false }
    }

    @AppStorage("workPath") private var workPath = BackupLocations.defaultWorkPath
    @State private var index: ProjectIndex?
    @State private var entries: [String: Entry] = [:]
    @State private var selection = ArchiveSelection()
    @State private var expanded: Set<String> = []
    @State private var loading = true
    @State private var scanning = false
    @State private var selectionReadable = true
    @State private var notice: String?

    private let archiveTint = Color(red: 0.18, green: 0.57, blue: 0.54)
    private let sizeWidth: CGFloat = 105
    private let archiveWidth: CGFloat = 114

    private var rows: [Entry] {
        var result: [Entry] = []
        func add(_ folder: ProjectFolder) {
            for child in folder.children {
                if let entry = entries[child.id] { result.append(entry) }
                if expanded.contains(child.id) { add(child) }
            }
            for file in folder.files {
                if let entry = entries[path(parent: folder.id, name: file.name)] { result.append(entry) }
            }
        }
        if let index { add(index.root) }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            summary
            contents
            bottomBar
        }
        .padding(24)
        .frame(minWidth: 590, minHeight: 420)
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: workPath) { await load(sourcePath: workPath) }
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
                Text("Archiefplanning").font(.system(size: 25, weight: .semibold))
                Text((workPath as NSString).abbreviatingWithTildeInPath)
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(workPath)
            }
            Spacer(minLength: 8)
            if loading || scanning { ProgressView().controlSize(.small) }
            Button {
                let source = workPath
                Task { await scan(sourcePath: source) }
            } label: {
                Label(index == nil ? "Scan werkmap" : "Scan opnieuw", systemImage: "arrow.clockwise")
            }
            .controlSize(.large)
            .disabled(loading || scanning)
        }
    }

    private var summary: some View {
        let selectedEntries = selection.roots.compactMap { entries[$0] }
        let planned = selectedEntries.reduce(Int64(0)) { $0 + ($1.bytes ?? 0) }
        let remaining = index.map { max(0, $0.root.bytes - planned) }
        return HStack(spacing: 12) {
            metric("Nu in werkmap", bytes: index?.root.bytes, symbol: "folder", tint: .primary)
            metric("Naar archief", bytes: index == nil ? nil : planned, symbol: "archivebox", tint: archiveTint)
            metric("Resterend", bytes: remaining, symbol: "internaldrive", tint: .primary)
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
                Text("Grootte").frame(width: sizeWidth, alignment: .trailing)
                Text("Archiveren").frame(width: archiveWidth)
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
        return HStack(spacing: 12) {
            HStack(spacing: 7) {
                if entry.expandable {
                    Button {
                        if !expanded.insert(entry.id).inserted { expanded.remove(entry.id) }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: expanded.contains(entry.id) ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary).frame(width: 14)
                            nameLabel(entry)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel((expanded.contains(entry.id) ? "Klap in: " : "Klap uit: ") + entry.name)
                } else {
                    Color.clear.frame(width: 14, height: 1)
                    nameLabel(entry)
                }
            }
            .padding(.leading, CGFloat(min(entry.depth, 10)) * 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(entry.id)
            Text(entry.bytes.map { (entry.incomplete ? "≥ " : "") + size($0) } ?? "—")
                .monospacedDigit().foregroundStyle(.secondary)
                .frame(width: sizeWidth, alignment: .trailing)
            Toggle("Archiveer " + entry.id, isOn: Binding(
                get: { checked },
                set: { value in save(entry.id, selected: value) }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .tint(archiveTint)
            .disabled(inherited != nil || !selectionReadable || loading || scanning)
            .help(inherited.map { "Inbegrepen via " + $0 } ?? "Neem op in het archiefplan")
            .frame(width: archiveWidth)
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .frame(height: 34)
        .background(checked ? archiveTint.opacity(0.08) : Color.clear)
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

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label("Je keuzes worden als planning bewaard", systemImage: "checkmark.circle")
                Spacer()
                if let index {
                    Text("Scan \(index.scannedAt.formatted(date: .abbreviated, time: .shortened))")
                }
            }
            .foregroundStyle(.secondary)
            if let index, index.skippedEntries > 0 {
                Text("Schatting op basis van leesbare bestanden · \(index.skippedEntries) onderdelen overgeslagen")
                    .foregroundStyle(.orange)
            }
            if let notice { Text(notice).foregroundStyle(.orange).textSelection(.enabled) }
        }
        .font(.caption)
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
        expanded = []
        notice = nil
        do {
            selection = try ProjectStore.read(ArchiveSelection.self, from: ArchiveSelection.fileURL(for: sourcePath)) ?? .init()
            selectionReadable = true
        } catch {
            selection = .init()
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
                try ProjectIndex.scan(source: URL(fileURLWithPath: sourcePath, isDirectory: true))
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
    }

    private func save(_ path: String, selected: Bool) {
        var updated = selection
        updated.set(path, selected: selected)
        do {
            try ProjectStore.write(updated, to: ArchiveSelection.fileURL(for: workPath))
            selection = updated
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
