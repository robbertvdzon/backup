import CryptoKit
import Foundation

struct AgentState: Codable, Equatable {
    enum Phase: String, Codable { case waiting, checking, copying, verifying, done, unchanged, failed }
    var phase: Phase = .waiting
    var lastSuccess: Date?
    var detail: String?
    var source: String?
    var volumeID: String?
    var updated = Date()

    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/WerkmapBackup", isDirectory: true)
    static let statusURL = directory.appendingPathComponent("mirror-status.json")
    static let requestURL = directory.appendingPathComponent("start-request")

    static func read(from url: URL = statusURL) -> Self {
        guard let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return state
    }

    func write(to url: URL = statusURL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

struct BackupFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct BackupEngine {
    private struct Entry: Codable, Equatable {
        let kind: String
        let content: String
    }

    private typealias Manifest = [String: Entry]
    private let files = FileManager.default

    func run(source: URL, destination: URL, volumeID: String,
             checkVolume: () throws -> Void,
             report: (AgentState.Phase) throws -> Void) throws -> Date? {
        let source = source.standardizedFileURL
        let target = destination.resolvingSymlinksInPath().standardizedFileURL
        let sourcePath = source.resolvingSymlinksInPath().path
        guard sourcePath != target.path, sourcePath != "/",
              !target.path.hasPrefix(sourcePath + "/"),
              !sourcePath.hasPrefix(target.path + "/") else {
            throw BackupFailure("De werkmap en back-upmap moeten gescheiden zijn.")
        }
        try report(.checking)
        try checkVolume()
        let expected = try scan(source)
        try checkVolume()

        let parent = destination.deletingLastPathComponent()
        let marker = parent.appendingPathComponent(".werkmap-backup-bron")
        let identity = Data((volumeID + "\n" + source.path).utf8)
        if let saved = try? Data(contentsOf: marker), saved != identity {
            throw BackupFailure("Deze SSD-back-up hoort bij een andere werkmap.")
        }
        if let attributes = try? files.attributesOfItem(atPath: destination.path) {
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw BackupFailure("De back-uplocatie moet een echte map zijn.")
            }
            if !files.fileExists(atPath: marker.path),
               try !files.contentsOfDirectory(atPath: destination.path).isEmpty {
                let preserved = parent.appendingPathComponent("werkmap-backup-bewaard-" + UUID().uuidString)
                try checkVolume()
                try files.moveItem(at: destination, to: preserved)
            }
        }
        let newMirror = !files.fileExists(atPath: destination.path)
        if newMirror {
            try checkVolume()
            try files.createDirectory(at: destination, withIntermediateDirectories: false)
        }
        if !files.fileExists(atPath: marker.path) {
            try identity.write(to: marker, options: [.atomic])
        }
        guard try Data(contentsOf: marker) == identity else {
            throw BackupFailure("De bestaande SSD-back-up kon niet worden gekoppeld aan deze werkmap.")
        }

        let existing = try scan(destination)
        try checkVolume()
        if existing == expected { return newMirror ? Date() : nil }

        try report(.copying)
        let removed = existing.keys.filter { path in
            expected[path] == nil || expected[path]?.kind != existing[path]?.kind
        }
        // Remove old paths first so case-only renames work on case-insensitive SSDs.
        guard try scan(source) == expected else {
            throw BackupFailure("De werkmap is gewijzigd. Probeer opnieuw.")
        }
        try remove(removed, from: destination, checkVolume: checkVolume)

        let changed = expected.keys.filter { expected[$0] != existing[$0] }.sorted()
        for path in changed {
            guard let entry = expected[path] else { continue }
            try checkVolume()
            let output = destination.appendingPathComponent(path)
            if entry.kind == "map" {
                try files.createDirectory(at: output, withIntermediateDirectories: false)
            } else {
                try copy(source.appendingPathComponent(path), to: output, checkVolume: checkVolume)
            }
        }

        try report(.verifying)
        guard try scan(source) == expected else {
            throw BackupFailure("De werkmap is tijdens het kopiëren veranderd. Probeer opnieuw.")
        }
        guard try scan(destination) == expected else {
            throw BackupFailure("De SSD-kopie wijkt nog af van de werkmap.")
        }
        try checkVolume()
        return Date()
    }

    private func remove(_ paths: [String], from destination: URL, checkVolume: () throws -> Void) throws {
        for path in paths.sorted(by: { $0.count > $1.count }) {
            try checkVolume()
            let item = destination.appendingPathComponent(path)
            try files.removeItem(at: item)
        }
    }

    private func copy(_ source: URL, to destination: URL, checkVolume: () throws -> Void) throws {
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".werkmapbackup-tijdelijk-" + UUID().uuidString)
        defer {
            if (try? checkVolume()) != nil { try? files.removeItem(at: staging) }
        }
        // copyItem preserves symbolic links and native file metadata.
        try files.copyItem(at: source, to: staging)
        try checkVolume()
        guard rename(staging.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func scan(_ folder: URL) throws -> Manifest {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        let requested = URL(fileURLWithPath: folder.path)
        let values = try requested.resourceValues(forKeys: keys)
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw BackupFailure("De werkmap moet een echte, toegankelijke map zijn.")
        }
        let root = requested.resolvingSymlinksInPath().standardizedFileURL
        var enumerationError: Error?
        guard let enumerator = files.enumerator(
            at: root, includingPropertiesForKeys: Array(keys),
            errorHandler: { _, error in enumerationError = error; return false }
        ) else { throw BackupFailure("De map kan niet worden gelezen.") }

        let prefix = root.path + "/"
        var entries: Manifest = [:]
        for case let url as URL in enumerator {
            let fullPath = url.standardizedFileURL.path
            guard fullPath.hasPrefix(prefix) else {
                throw BackupFailure("Een bestand valt buiten de te controleren map.")
            }
            let path = String(fullPath.dropFirst(prefix.count))
            let metadata = try url.resourceValues(forKeys: keys)
            if metadata.isSymbolicLink == true {
                entries[path] = Entry(kind: "link", content: try files.destinationOfSymbolicLink(atPath: url.path))
            } else if metadata.isDirectory == true {
                entries[path] = Entry(kind: "map", content: "")
            } else if metadata.isRegularFile == true {
                entries[path] = Entry(kind: "bestand", content: try hash(url))
            } else {
                throw BackupFailure("Onbekend bestandstype in de werkmap: \(path)")
            }
        }
        if let enumerationError { throw enumerationError }
        return entries
    }

    private func hash(_ url: URL) throws -> String {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var digest = SHA256()
        while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            digest.update(data: chunk)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
