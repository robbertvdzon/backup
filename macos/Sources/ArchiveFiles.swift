import CryptoKit
import Darwin
import Foundation

// Darwin exposes creation, modification and access timestamps for copying. The kernel
// owns inode change time (ctime); it is useful for cache invalidation, never for copying.
struct FileTimes {
    let info: stat

    init(_ url: URL) throws {
        var value = stat()
        guard lstat(url.path, &value) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        info = value
    }

    static func stamp(_ value: timespec) -> String { "\(value.tv_sec).\(value.tv_nsec)" }
    var modified: String { Self.stamp(info.st_mtimespec) }
    var created: String { Self.stamp(info.st_birthtimespec) }
    var cacheKey: String {
        "\(info.st_dev)/\(info.st_ino)/\(info.st_size)/" + modified + "/" + Self.stamp(info.st_ctimespec)
    }

    func apply(to path: String, relativeTo directory: Int32 = AT_FDCWD) throws {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_CRTIME | ATTR_CMN_MODTIME | ATTR_CMN_ACCTIME)
        var times = [info.st_birthtimespec, info.st_mtimespec, info.st_atimespec]
        let result = times.withUnsafeMutableBytes { buffer in
            setattrlistat(directory, path, &attributes, buffer.baseAddress, buffer.count, UInt32(FSOPT_NOFOLLOW))
        }
        guard result == 0 else {
            throw WorkflowError("Tijdstempels konden niet worden overgenomen voor " + path + ": " + String(cString: strerror(errno)))
        }
        var saved = stat()
        guard fstatat(directory, path, &saved, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard Self.stamp(saved.st_mtimespec) == modified, Self.stamp(saved.st_birthtimespec) == created else {
            throw WorkflowError("De bestemming bewaart de aanmaak- of wijzigingstijd niet met dezelfde precisie: " + path)
        }
    }
}

struct ArchiveEntry: Codable, Equatable {
    enum Kind: String, Codable { case directory, file, link }
    let kind: Kind
    let bytes: Int64
    let modified: Date?
    let link: String?
    var modificationStamp: String?
    var creationStamp: String?
    var changeStamp: String?
}

struct ArchiveInventory: Codable {
    var entries: [String: ArchiveEntry]
    var bytes: Int64 { entries.values.reduce(0) { $0 + $1.bytes } }

    static let metadata: Set<String> = [
        ".Spotlight-V100", ".Trashes", ".fseventsd", ".TemporaryItems",
        ".DocumentRevisions-V100", ".DS_Store", ".VolumeIcon.icns", ".bzvol", ".werkmap-archief.json"
    ]

    static func scan(_ root: URL, excludingArchive: Bool = false, directoryTimes: (String, FileTimes) -> Void = { _, _ in }) throws -> Self {
        let fm = FileManager.default
        let root = root.resolvingSymlinksInPath().standardizedFileURL
        guard (try root.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true else {
            throw WorkflowError("De bron is geen toegankelijke map.")
        }
        var entries: [String: ArchiveEntry] = [:]
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
                                        .fileSizeKey, .contentModificationDateKey]
        func walk(_ directory: URL, prefix: String) throws {
            for item in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) {
                let name = item.lastPathComponent
                if prefix.isEmpty && (metadata.contains(name) || excludingArchive && name == "archief") { continue }
                let path = prefix.isEmpty ? name : prefix + "/" + name
                let values = try item.resourceValues(forKeys: keys)
                let times = try FileTimes(item)
                if values.isSymbolicLink == true {
                    entries[path] = ArchiveEntry(kind: .link, bytes: 0, modified: nil,
                                                 link: try fm.destinationOfSymbolicLink(atPath: item.path))
                } else if values.isDirectory == true {
                    entries[path] = ArchiveEntry(kind: .directory, bytes: 0, modified: nil, link: nil)
                    directoryTimes(path, times)
                    try walk(item, prefix: path)
                } else if values.isRegularFile == true, let size = values.fileSize {
                    entries[path] = ArchiveEntry(kind: .file, bytes: Int64(size),
                                                 modified: values.contentModificationDate, link: nil)
                } else {
                    throw WorkflowError("Onleesbaar of onbekend bestandstype: " + path)
                }
                entries[path]?.modificationStamp = times.modified
                entries[path]?.creationStamp = times.created
                entries[path]?.changeStamp = FileTimes.stamp(times.info.st_ctimespec)
            }
        }
        try walk(root, prefix: "")
        return Self(entries: entries)
    }

    func signature() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return SHA256.hash(data: try encoder.encode(entries)).map { String(format: "%02x", $0) }.joined()
    }
}

enum ArchiveFiles {
    static let fm = FileManager.default

    static func relative(_ path: String) throws {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"),
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              components.first != "archief" else {
            throw WorkflowError("Ongeldig of gereserveerd mappad.")
        }
    }

    static func item(_ path: String, under root: URL) throws -> URL {
        try relative(path)
        var cursor = root
        for component in path.split(separator: "/") {
            cursor.appendPathComponent(String(component))
            if let attrs = try? fm.attributesOfItem(atPath: cursor.path),
               attrs[.type] as? FileAttributeType == .typeSymbolicLink {
                throw WorkflowError("Een bewerking kan niet door een symbolische link lopen: " + path)
            }
        }
        return cursor
    }

    static func ensureParents(of destination: URL, under root: URL) throws {
        let root = root.standardizedFileURL
        let parent = destination.deletingLastPathComponent().standardizedFileURL
        guard parent.path == root.path || parent.path.hasPrefix(root.path + "/") else {
            throw WorkflowError("De bestemming valt buiten de ingestelde map.")
        }
        let relative = String(parent.path.dropFirst(root.path.count)).split(separator: "/")
        var cursor = root
        for part in relative {
            cursor.appendPathComponent(String(part), isDirectory: true)
            if let attrs = try? fm.attributesOfItem(atPath: cursor.path) {
                guard attrs[.type] as? FileAttributeType == .typeDirectory else {
                    throw WorkflowError("Een bovenliggende bestemming is geen echte map.")
                }
            } else {
                try fm.createDirectory(at: cursor, withIntermediateDirectories: false)
            }
        }
    }

    static func digest(_ url: URL) throws -> String {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        return try digest(descriptor: descriptor)
    }

    private static func digest(descriptor: Int32) throws -> String {
        let duplicate = dup(descriptor)
        guard duplicate >= 0 else { throw POSIXError(.EIO) }
        let file = FileHandle(fileDescriptor: duplicate, closeOnDealloc: true)
        defer { try? file.close() }
        try file.seek(toOffset: 0)
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0 else { throw POSIXError(.EIO) }
        let count = fgetxattr(descriptor, "com.apple.ResourceFork", nil, 0, 0, 0)
        if count < 0 && errno != ENOATTR && errno != ENOTSUP {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var hash = SHA256()
        // Prefix both fork lengths so their boundary is part of the content identity.
        hash.update(data: Data("\(attributes.st_size):\(max(0, count)):".utf8))
        while let data = try file.read(upToCount: 1024 * 1024), !data.isEmpty { hash.update(data: data) }
        if count > 0 {
            var data = Data(count: count)
            let read = data.withUnsafeMutableBytes {
                fgetxattr(descriptor, "com.apple.ResourceFork", $0.baseAddress, count, 0, 0)
            }
            guard read == count else { throw WorkflowError("Een resourcefork veranderde tijdens de controle.") }
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func checkedCopy(_ source: URL, to destination: URL, verifyDisk: () throws -> Void) throws {
        try verifyDisk()
        let parent = destination.deletingLastPathComponent()
        let directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directory >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(directory) }
        try verifyDisk()
        var held = stat()
        var current = stat()
        guard fstat(directory, &held) == 0, stat(parent.path, &current) == 0,
              held.st_dev == current.st_dev, held.st_ino == current.st_ino else {
            throw WorkflowError("De bestemming is tijdens het openen veranderd.")
        }
        let temporary = ".werkmap-kopie-" + UUID().uuidString
        defer { unlinkat(directory, temporary, 0) }
        let times = try FileTimes(source)
        let attributes = try fm.attributesOfItem(atPath: source.path)
        if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
            let link = try fm.destinationOfSymbolicLink(atPath: source.path)
            guard symlinkat(link, directory, temporary) == 0 else { throw POSIXError(.EIO) }
            guard try fm.destinationOfSymbolicLink(atPath: source.path) == link else {
                throw WorkflowError("Een symbolische link is tijdens het kopiëren veranderd.")
            }
        } else {
            let input = open(source.path, O_RDONLY | O_NOFOLLOW)
            guard input >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(input) }
            let before = try digest(descriptor: input)
            let output = openat(directory, temporary, O_CREAT | O_EXCL | O_RDWR, 0o600)
            guard output >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(output) }
            guard lseek(input, 0, SEEK_SET) >= 0,
                  fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_ALL)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            let copied = try digest(descriptor: output)
            guard copied == before, try digest(source) == before else {
                throw WorkflowError("Een bronbestand veranderde tijdens het kopiëren.")
            }
            guard fsync(output) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        try verifyDisk()
        guard try FileTimes(source).cacheKey == times.cacheKey else { throw WorkflowError("De bron veranderde tijdens het kopiëren.") }
        try times.apply(to: temporary, relativeTo: directory)
        // Both names are relative to the held directory, even if the SSD is disconnected.
        guard renameat(directory, temporary, directory, destination.lastPathComponent) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    struct Pending {
        let paths: [String]
        let bytes: Int64
        var files: Int { paths.count }
    }

    static func pending(source: ArchiveInventory, target: ArchiveInventory, contentDifferences: Set<String> = []) -> Pending {
        let paths = source.entries.keys.filter { path in
            let item = source.entries[path]!
            guard let other = target.entries[path] else { return true }
            return item.kind != other.kind || item.bytes != other.bytes || item.link != other.link ||
                item.modificationStamp != other.modificationStamp || item.creationStamp != other.creationStamp ||
                item.modified != other.modified || contentDifferences.contains(path)
        }.sorted()
        return Pending(paths: paths, bytes: paths.reduce(0) { $0 + (source.entries[$1]?.bytes ?? 0) })
    }

    static func sync(_ source: URL, to destination: URL, excludingArchive: Bool = true,
                     exact: Bool = false, contentDifferences: Set<String> = [], verifyDisk: () throws -> Void,
                     progress: (Int, Int) throws -> Void) throws {
        try verifyDisk()
        let rootTimes = try FileTimes(source.resolvingSymlinksInPath())
        var directories: [String: FileTimes] = [:]
        let inventory = try ArchiveInventory.scan(source, excludingArchive: excludingArchive) { directories[$0] = $1 }
        var target = try ArchiveInventory.scan(destination, excludingArchive: excludingArchive)
        if exact {
            for path in target.entries.keys.sorted(by: { $0.count > $1.count }) {
                if let input = inventory.entries[path], input.kind != target.entries[path]?.kind {
                    try verifyDisk()
                    try fm.removeItem(at: destination.appendingPathComponent(path))
                }
            }
            target = try ArchiveInventory.scan(destination, excludingArchive: excludingArchive)
        }
        let changes = pending(source: inventory, target: target, contentDifferences: contentDifferences)
        for path in inventory.entries.keys.sorted() {
            let entry = inventory.entries[path]!
            let out = destination.appendingPathComponent(path)
            try verifyDisk()
            try ensureParents(of: out, under: destination)
            if let existing = target.entries[path], existing.kind != entry.kind {
                throw WorkflowError("Bestand/map-conflict bij " + path + ". Los dit eerst op.")
            }
            if entry.kind == .directory && target.entries[path] == nil {
                try fm.createDirectory(at: out, withIntermediateDirectories: false)
            }
        }
        try progress(0, changes.files)
        for (number, path) in changes.paths.enumerated() {
            let input = source.appendingPathComponent(path)
            let out = destination.appendingPathComponent(path)
            if inventory.entries[path]?.kind != .directory {
                try checkedCopy(input, to: out, verifyDisk: verifyDisk)
            }
            try progress(number + 1, changes.files)
        }
        if exact {
            for path in target.entries.keys.filter({ inventory.entries[$0] == nil }).sorted(by: { $0.count > $1.count }) {
                try verifyDisk()
                let item = destination.appendingPathComponent(path)
                if (try? fm.attributesOfItem(atPath: item.path)) != nil { try fm.removeItem(at: item) }
            }
        }
        // Creating or replacing a child changes the directory mtime, so restore it last.
        for (path, times) in directories {
            let out = destination.appendingPathComponent(path)
            let copied = try FileTimes(out)
            if times.modified != copied.modified || times.created != copied.created {
                try verifyDisk()
                try times.apply(to: out.path)
            }
        }
        try verifyDisk()
        // A staging or project directory represents the copied source itself;
        // the root of a shared SSD also contains the separate archive.
        if exact || !excludingArchive { try rootTimes.apply(to: destination.path) }
    }

    static func fingerprints(_ root: URL, excludingArchive: Bool = false,
                             progress: (Int, Int) throws -> Void = { _, _ in }) throws -> [String: String] {
        let inventory = try ArchiveInventory.scan(root, excludingArchive: excludingArchive)
        var values: [String: String] = [:]
        let total = inventory.entries.count
        try progress(0, total)
        for (path, entry) in inventory.entries {
            switch entry.kind {
            case .directory: values[path] = "directory"
            case .link: values[path] = "link:" + (entry.link ?? "")
            case .file: values[path] = try digest(root.appendingPathComponent(path))
            }
            try progress(values.count, total)
        }
        return values
    }

    static func verifyCopy(_ source: URL, target: URL,
                           progress: (String, Int, Int) throws -> Void = { _, _, _ in }) throws -> [String: String] {
        let expected = try fingerprints(source) { try progress("Bron controleren", $0, $1) }
        let copied = try fingerprints(target) { try progress("Kopie controleren", $0, $1) }
        guard expected.allSatisfy({ copied[$0.key] == $0.value }),
              try fingerprints(source, progress: { try progress("Bron opnieuw controleren", $0, $1) }) == expected else {
            throw WorkflowError("De inhoudscontrole is mislukt of de bron is gewijzigd.")
        }
        return expected
    }
}
