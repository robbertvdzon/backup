import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct FolderFiles: View {
    let folder: ProjectFolder?
    let source: String
    var available = true

    @State private var selected: String?
    @State private var preview: URL?
    @State private var notice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Bestanden").font(.headline)
                if let folder {
                    Text(folder.id.isEmpty ? source : folder.id)
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle)
                        .help(folder.id.isEmpty ? source : source + "/" + folder.id)
                }
            }
            .padding(14)
            Divider()
            if let preview {
                ImagePreview(url: preview) { self.preview = nil }
            } else if let folder {
                if folder.files.isEmpty {
                    Text("Geen bestanden in deze map")
                        .foregroundStyle(.secondary).font(.callout)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    HStack {
                        Text("Naam")
                        Spacer()
                        Text("Grootte")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(folder.files, id: \.name) { file in
                                HStack(spacing: 8) {
                                    Image(systemName: isImage(file.name) ? "photo" : "doc")
                                        .foregroundStyle(.secondary).frame(width: 18)
                                    Text(file.name).lineLimit(1).truncationMode(.middle)
                                        .help(file.name)
                                    Spacer(minLength: 5)
                                    Text(file.bytes.map {
                                        ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
                                    } ?? "—")
                                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                }
                                .font(.callout)
                                .padding(.horizontal, 14).frame(height: 35)
                                .background(selected == file.name ? Color.accentColor.opacity(0.12) : .clear)
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) { open(file, in: folder) }
                                .onTapGesture { selected = file.name }
                                .accessibilityElement(children: .combine)
                                .accessibilityAddTraits(.isButton)
                                .accessibilityAction(named: Text("Open bestand")) { open(file, in: folder) }
                                .contextMenu {
                                    Button("Open") { open(file, in: folder) }
                                    Button("Toon in Finder") { reveal(file, in: folder) }
                                }
                                Divider().padding(.horizontal, 14)
                            }
                        }
                    }
                }
            } else {
                Text("Selecteer links een map")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let notice {
                Text(notice).font(.caption).foregroundStyle(.orange)
                    .padding(12).textSelection(.enabled)
            } else if preview == nil {
                Text("Dubbelklik om te openen")
                    .font(.caption).foregroundStyle(.secondary).padding(12)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func isImage(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension
        return UTType(filenameExtension: ext)?.conforms(to: .image) == true
    }

    private func fileURL(_ file: ProjectFolder.File, in folder: ProjectFolder) -> URL? {
        guard available else { notice = "Koppel de SSD om dit bestand te openen."; return nil }
        let root = URL(fileURLWithPath: source, isDirectory: true).standardizedFileURL
        let directory = folder.id.isEmpty ? root : root.appendingPathComponent(folder.id)
        let url = directory.appendingPathComponent(file.name).standardizedFileURL
        guard url.path.hasPrefix(root.path + "/"),
              FileManager.default.fileExists(atPath: url.path) else {
            notice = "Bestand niet bereikbaar. Controleer de SSD of scan opnieuw."
            return nil
        }
        return url
    }

    private func open(_ file: ProjectFolder.File, in folder: ProjectFolder) {
        selected = file.name
        guard let url = fileURL(file, in: folder) else { return }
        notice = nil
        if isImage(file.name) {
            preview = url
        } else if !NSWorkspace.shared.open(url) {
            notice = "Dit bestand kon niet worden geopend. Controleer of een geschikte app is geïnstalleerd."
        }
    }

    private func reveal(_ file: ProjectFolder.File, in folder: ProjectFolder) {
        guard let url = fileURL(file, in: folder) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

struct DecodedPreview: @unchecked Sendable {
    let image: NSImage
    let width: Int
    let height: Int

    static func load(_ url: URL) throws -> Self {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return Self(image: NSImage(cgImage: cgImage, size: .zero),
                    width: (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? cgImage.width,
                    height: (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? cgImage.height)
    }
}

private struct ImagePreview: View {
    let url: URL
    let close: () -> Void

    @State private var decoded: DecodedPreview?
    @State private var error: String?
    @State private var zoom: Double = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button(action: close) { Label("Terug", systemImage: "chevron.left") }
                Spacer()
                Button {
                    NSWorkspace.shared.open(url)
                } label: { Image(systemName: "arrow.up.forward.app") }
                .help("Open met de standaardapp")
            }
            Text(url.lastPathComponent).font(.callout.weight(.medium))
                .lineLimit(2).truncationMode(.middle).help(url.lastPathComponent)
            if let decoded {
                GeometryReader { geometry in
                    ScrollView([.horizontal, .vertical]) {
                        let available = CGSize(width: max(1, geometry.size.width),
                                               height: max(1, geometry.size.height))
                        let ratio = min(available.width / decoded.image.size.width,
                                        available.height / decoded.image.size.height)
                        Image(nsImage: decoded.image)
                            .resizable()
                            .frame(width: decoded.image.size.width * ratio * zoom,
                                   height: decoded.image.size.height * ratio * zoom)
                            .frame(minWidth: available.width, minHeight: available.height)
                            .accessibilityLabel(url.lastPathComponent)
                    }
                }
                HStack {
                    Text("\(decoded.width) × \(decoded.height)").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button { zoom = max(1, zoom - 0.5) } label: { Image(systemName: "minus.magnifyingglass") }
                        .disabled(zoom <= 1).help("Zoom uit")
                    Button { zoom = min(4, zoom + 0.5) } label: { Image(systemName: "plus.magnifyingglass") }
                        .disabled(zoom >= 4).help("Zoom in")
                }
            } else if let error {
                Text(error).font(.callout).foregroundStyle(.secondary)
                Spacer()
            } else {
                ProgressView("Afbeelding laden…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(12)
        .task(id: url) {
            decoded = nil
            error = nil
            zoom = 1
            do {
                let result = try await Task.detached(priority: .utility) {
                    try DecodedPreview.load(url)
                }.value
                guard !Task.isCancelled else { return }
                decoded = result
            } catch {
                guard !Task.isCancelled else { return }
                self.error = "De afbeelding kon niet worden weergegeven. Je kunt haar met de standaardapp openen."
            }
        }
    }
}
