import CryptoKit
import Foundation

struct ProjectFolder: Codable, Identifiable {
    struct File: Codable {
        let name: String
        let bytes: Int64?
    }

    let id: String
    let name: String
    let bytes: Int64
    let incomplete: Bool
    let files: [File]
    let children: [ProjectFolder]
}

struct ProjectIndex: Codable {
    var volumeID: String? = nil
    let scannedAt: Date
    let sourcePath: String
    let root: ProjectFolder
    let skippedEntries: Int

    static let cacheURL = AppFiles.directory.appendingPathComponent("ssd-selection-index.json")

    static func scan(source: URL, excluding: Set<String> = []) throws -> Self {
        let root = source.resolvingSymlinksInPath().standardizedFileURL
        var scanner = Scanner(excludedRoots: excluding)
        let catalog = try scanner.folder(root, relativePath: "")
        return Self(scannedAt: Date(), sourcePath: source.path, root: catalog,
                    skippedEntries: scanner.skippedEntries)
    }

    private struct Scanner {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        var skippedEntries = 0
        var excludedRoots: Set<String>
        let volumeMetadata: Set<String> = [
            ".Spotlight-V100", ".Trashes", ".fseventsd", ".TemporaryItems",
            ".DocumentRevisions-V100", ".DS_Store", ".VolumeIcon.icns", ".bzvol", ".werkmap-archief.json"
        ]

        mutating func folder(_ url: URL, relativePath: String) throws -> ProjectFolder {
            try Task.checkCancellation()
            let entries: [URL]
            do {
                entries = try FileManager.default.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: Array(keys)
                )
            } catch {
                guard !relativePath.isEmpty else { throw error }
                skippedEntries += 1
                return ProjectFolder(id: relativePath, name: url.lastPathComponent, bytes: 0,
                                     incomplete: true, files: [], children: [])
            }
            var children: [ProjectFolder] = []
            var files: [ProjectFolder.File] = []
            var bytes: Int64 = 0
            var incomplete = false
            for entry in entries {
                try Task.checkCancellation()
                if relativePath.isEmpty && (volumeMetadata.contains(entry.lastPathComponent) || excludedRoots.contains(entry.lastPathComponent)) { continue }
                guard let values = try? entry.resourceValues(forKeys: keys) else {
                    skippedEntries += 1
                    incomplete = true
                    continue
                }
                let name = entry.lastPathComponent
                if values.isSymbolicLink == true {
                    files.append(.init(name: name, bytes: nil))
                } else if values.isDirectory == true {
                    let path = relativePath.isEmpty ? name : relativePath + "/" + name
                    let child = try folder(entry, relativePath: path)
                    children.append(child)
                    bytes += child.bytes
                    incomplete = incomplete || child.incomplete
                } else if values.isRegularFile == true, let size = values.fileSize {
                    let count = Int64(size)
                    bytes += count
                    files.append(.init(name: name, bytes: count))
                } else {
                    skippedEntries += 1
                    incomplete = true
                    files.append(.init(name: name, bytes: nil))
                }
            }
            children.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            files.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            return ProjectFolder(id: relativePath, name: url.lastPathComponent, bytes: bytes,
                                 incomplete: incomplete, files: files, children: children)
        }
    }
}

/// One row per relative folder. A logical file uses the working size first, then its SSD copy,
/// then the archived version. Stored bytes count each physical location separately.
struct ProjectLocations: Identifiable {
    let id: String
    let name: String
    let work: ProjectFolder?
    let disk: ProjectFolder?
    let archive: ProjectFolder?
    let children: [ProjectLocations]
    let total: Int64
    var diskBytes: Int64 { (disk?.bytes ?? 0) + (archive?.bytes ?? 0) }
    var incomplete: Bool { work?.incomplete == true || disk?.incomplete == true || archive?.incomplete == true }

    init?(work: ProjectFolder?, disk: ProjectFolder?, archive: ProjectFolder?) {
        guard let folder = work ?? disk ?? archive else { return nil }
        id = folder.id
        name = folder.name
        self.work = work
        self.disk = disk
        self.archive = archive
        func byName(_ folder: ProjectFolder?) -> [String: ProjectFolder] {
            Dictionary(uniqueKeysWithValues: (folder?.children ?? []).map { ($0.name, $0) })
        }
        let working = byName(work), copies = byName(disk), stored = byName(archive)
        children = Set(working.keys).union(copies.keys).union(stored.keys)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .compactMap { ProjectLocations(work: working[$0], disk: copies[$0], archive: stored[$0]) }
        var sizes: [String: Int64] = [:]
        for location in [archive, disk, work] {
            for file in location?.files ?? [] { sizes[file.name] = file.bytes ?? 0 }
        }
        total = children.reduce(sizes.values.reduce(0, +)) { $0 + $1.total }
    }
}

struct ArchiveSelection: Codable, Equatable {
    var paths: Set<String> = []

    static func fileURL(for sourcePath: String, restoring: Bool = false) -> URL {
        let digest = SHA256.hash(data: Data(sourcePath.utf8)).map { String(format: "%02x", $0) }.joined()
        return AppFiles.directory.appendingPathComponent((restoring ? "restore-selection-" : "archive-selection-") + digest + ".json")
    }

    func selectedParent(of path: String) -> String? {
        var parent = path
        while let separator = parent.lastIndex(of: "/") {
            parent = String(parent[..<separator])
            if paths.contains(parent) { return parent }
        }
        return nil
    }

    mutating func set(_ path: String, selected: Bool) {
        guard selectedParent(of: path) == nil else { return }
        if selected { paths.insert(path) } else { paths.remove(path) }
    }

    var roots: Set<String> {
        paths.filter { selectedParent(of: $0) == nil }
    }
}

enum ProjectStore {
    static func read<Value: Decodable>(_ type: Value.Type, from url: URL) throws -> Value? {
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    static func update<Value: Codable>(_ type: Value.Type, at url: URL, fallback: Value,
                                       change: (inout Value) -> Void) throws -> Value {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = open(url.path + ".lock", O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { flock(descriptor, LOCK_UN) }
        var value = try read(type, from: url) ?? fallback
        change(&value)
        try write(value, to: url)
        return value
    }

    static func write<Value: Encodable>(_ value: Value, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}

struct ArchiveTotals {
    var bytesByPath: [String: Int64] = [:]
    var partialPaths: Set<String> = []

    init(root: ProjectFolder, selection: ArchiveSelection) {
        @discardableResult
        func calculate(_ folder: ProjectFolder, inherited: Bool) -> (bytes: Int64, selected: Bool) {
            let full = inherited || selection.paths.contains(folder.id)
            var subtotal: Int64 = 0
            var anySelected = full
            for child in folder.children {
                let result = calculate(child, inherited: full)
                subtotal += result.bytes
                anySelected = anySelected || result.selected
            }
            // Older archive plans may include individual files. Preserve their accounting.
            for file in folder.files {
                let path = folder.id.isEmpty ? file.name : folder.id + "/" + file.name
                if full || selection.paths.contains(path) {
                    subtotal += file.bytes ?? 0
                    anySelected = true
                }
            }
            let total = full ? folder.bytes : min(folder.bytes, subtotal)
            bytesByPath[folder.id] = total
            if anySelected && !full { partialPaths.insert(folder.id) }
            return (total, anySelected)
        }
        calculate(root, inherited: false)
    }
}
