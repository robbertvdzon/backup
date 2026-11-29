import CryptoKit
import Foundation

struct ProjectFolder: Codable, Identifiable {
    struct File: Codable {
        let name: String
        let bytes: Int64?
        var modified: String?
        var created: String?
        var identity: String?
        var digest: String?
    }

    let id: String
    let name: String
    let bytes: Int64
    let incomplete: Bool
    let files: [File]
    let children: [ProjectFolder]
    var modified: String?
    var created: String?
    var directoryIdentity: String?
    var changedSinceScan: Bool?

    func contentDifferences(from copy: ProjectFolder, into paths: inout Set<String>) {
        let copies = Dictionary(uniqueKeysWithValues: copy.files.map { ($0.name, $0) })
        for file in files {
            if let digest = file.digest, let other = copies[file.name]?.digest, digest != other {
                paths.insert(id.isEmpty ? file.name : id + "/" + file.name)
            }
        }
        let folders = Dictionary(uniqueKeysWithValues: copy.children.map { ($0.name, $0) })
        for child in children {
            if let other = folders[child.name] { child.contentDifferences(from: other, into: &paths) }
        }
    }
}

struct ProjectIndex: Codable {
    var volumeID: String? = nil
    let scannedAt: Date
    let sourcePath: String
    let root: ProjectFolder
    let skippedEntries: Int

    static let cacheURL = AppFiles.directory.appendingPathComponent("ssd-selection-index.json")

    static func scan(source: URL, excluding: Set<String> = [], verifyContents: Bool = false,
                     previous: ProjectIndex? = nil, revisit: Set<String>? = nil, scanningFile: ((String) throws -> Void)? = nil) throws -> Self {
        let root = source.resolvingSymlinksInPath().standardizedFileURL
        var scanner = Scanner(excludedRoots: excluding, verifyContents: verifyContents, revisit: revisit, scanningFile: scanningFile)
        let catalog = try scanner.folder(root, relativePath: "", previous: previous?.sourcePath == source.path ? previous?.root : nil)
        return Self(scannedAt: Date(), sourcePath: source.path, root: catalog,
                    skippedEntries: scanner.skippedEntries)
    }

    private struct Scanner {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        var skippedEntries = 0
        var excludedRoots: Set<String>
        var verifyContents: Bool
        var revisit: Set<String>?
        let scanningFile: ((String) throws -> Void)?
        let volumeMetadata: Set<String> = [
            ".Spotlight-V100", ".Trashes", ".fseventsd", ".TemporaryItems",
            ".DocumentRevisions-V100", ".DS_Store", ".VolumeIcon.icns", ".bzvol", ".werkmap-archief.json"
        ]

        mutating func folder(_ url: URL, relativePath: String, previous: ProjectFolder?) throws -> ProjectFolder {
            try Task.checkCancellation()
            let priorFiles = Dictionary(uniqueKeysWithValues: (previous?.files ?? []).map { ($0.name, $0) })
            let priorChildren = Dictionary(uniqueKeysWithValues: (previous?.children ?? []).map { ($0.name, $0) })
            let directoryTimes = try? FileTimes(url)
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
                    let times = try? FileTimes(entry)
                    let link = try? FileManager.default.destinationOfSymbolicLink(atPath: entry.path)
                    if verifyContents && (times == nil || link == nil) { skippedEntries += 1; incomplete = true }
                    files.append(.init(name: name, bytes: nil, modified: times?.modified, created: times?.created, identity: times?.cacheKey, digest: link.map { "link:" + $0 }))
                } else if values.isDirectory == true {
                    let path = relativePath.isEmpty ? name : relativePath + "/" + name
                    if let revisit, !revisit.contains(path), let prior = priorChildren[name] {
                        children.append(prior)
                        bytes += prior.bytes
                        incomplete = incomplete || prior.incomplete
                        continue
                    }
                    var child = try folder(entry, relativePath: path, previous: priorChildren[name])
                    if previous?.modified != nil && priorChildren[name] == nil { child.changedSinceScan = true }
                    children.append(child)
                    bytes += child.bytes
                    incomplete = incomplete || child.incomplete
                } else if values.isRegularFile == true, let size = values.fileSize {
                    let count = Int64(size)
                    bytes += count
                    let times = try? FileTimes(entry)
                    var digest: String?
                    if verifyContents && times == nil { skippedEntries += 1; incomplete = true }
                    if verifyContents, let times {
                        if let prior = priorFiles[name], prior.identity == times.cacheKey, prior.bytes == count {
                            digest = prior.digest
                        }
                        if digest == nil {
                            try scanningFile?(entry.lastPathComponent)
                            digest = try? ArchiveFiles.digest(entry)
                            if (try? FileTimes(entry).cacheKey) != times.cacheKey { digest = nil }
                        }
                        if digest == nil { incomplete = true; skippedEntries += 1 }
                    }
                    files.append(.init(name: name, bytes: count, modified: times?.modified, created: times?.created,
                                       identity: times?.cacheKey, digest: digest))
                } else {
                    skippedEntries += 1
                    incomplete = true
                    files.append(.init(name: name, bytes: nil))
                }
            }
            children.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            files.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let changed = previous.flatMap { prior -> Bool? in
                guard prior.modified != nil else { return nil } // First scan after upgrading an older index.
                if prior.modified != directoryTimes?.modified || priorChildren.count != children.count || priorFiles.count != files.count {
                    return true
                }
                if children.contains(where: { priorChildren[$0.name] == nil || $0.changedSinceScan == true }) { return true }
                return files.contains { file in
                    guard let last = priorFiles[file.name] else { return true }
                    return file.bytes != last.bytes || file.modified != last.modified || file.identity != last.identity ||
                        (last.digest != nil && file.digest != nil && last.digest != file.digest)
                }
            }
            return ProjectFolder(id: relativePath, name: url.lastPathComponent, bytes: bytes,
                                 incomplete: incomplete || directoryTimes == nil || directoryTimes?.modified != (try? FileTimes(url).modified),
                                 files: files, children: children, modified: directoryTimes?.modified, created: directoryTimes?.created, directoryIdentity: directoryTimes?.nodeID, changedSinceScan: changed)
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
    enum Comparison { case identical, different, unknown }
    let comparison: Comparison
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
        guard let work, let disk else { comparison = .different; return }
        guard !work.incomplete, !disk.incomplete else { comparison = .unknown; return }
        let copiesByName = Dictionary(uniqueKeysWithValues: disk.files.map { ($0.name, $0) })
        var result: Comparison = .identical
        if work.files.count != disk.files.count || children.contains(where: { $0.comparison == .different && ($0.work != nil || $0.disk != nil) }) {
            comparison = .different
            return
        }
        if children.contains(where: { $0.comparison == .unknown }) { result = .unknown }
        if !id.isEmpty {
            if work.modified == nil || disk.modified == nil { result = .unknown }
            else if work.modified != disk.modified || work.created != disk.created { comparison = .different; return }
        }
        for file in work.files {
            guard let copy = copiesByName[file.name], file.bytes == copy.bytes else { comparison = .different; return }
            guard let modified = file.modified, let other = copy.modified else { result = .unknown; continue }
            if modified != other || file.created != copy.created { comparison = .different; return }
            guard let digest = file.digest, let otherDigest = copy.digest else { result = .unknown; continue }
            if digest != otherDigest { comparison = .different; return }
        }
        comparison = result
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
    var bytes: Int64 = 0
    var partialPaths: Set<String> = []

    init(root: ProjectFolder, selection: ArchiveSelection) {
        for path in selection.roots {
            let components = path.split(separator: "/")
            var folder = root
            var parents: [String] = []
            for (offset, part) in components.enumerated() {
                parents.append(folder.id)
                if let child = folder.children.first(where: { $0.name == part }) {
                    folder = child
                    if offset == components.count - 1 {
                        bytes += child.bytes
                        partialPaths.formUnion(parents)
                    }
                } else {
                    // Older plans can contain individual files.
                    if offset == components.count - 1, let file = folder.files.first(where: { $0.name == part }) {
                        bytes += file.bytes ?? 0
                        partialPaths.formUnion(parents)
                    }
                    break
                }
            }
        }
    }
}
