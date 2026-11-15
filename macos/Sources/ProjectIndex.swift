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
    let scannedAt: Date
    let sourcePath: String
    let root: ProjectFolder
    let skippedEntries: Int

    static let cacheURL = AgentState.directory.appendingPathComponent("archive-work-index.json")

    static func scan(source: URL) throws -> Self {
        let root = source.resolvingSymlinksInPath().standardizedFileURL
        var scanner = Scanner()
        let catalog = try scanner.folder(root, relativePath: "")
        return Self(scannedAt: Date(), sourcePath: source.path, root: catalog,
                    skippedEntries: scanner.skippedEntries)
    }

    private struct Scanner {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]
        var skippedEntries = 0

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

struct ArchiveSelection: Codable, Equatable {
    var paths: Set<String> = []

    static func fileURL(for sourcePath: String) -> URL {
        let digest = SHA256.hash(data: Data(sourcePath.utf8)).map { String(format: "%02x", $0) }.joined()
        return AgentState.directory.appendingPathComponent("archive-selection-" + digest + ".json")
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

    static func write<Value: Encodable>(_ value: Value, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
