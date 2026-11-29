import Foundation

/// A one-way delta for the two active trees. Extra SSD entries are deliberately retained.
struct WorkSyncPlan {
    struct FileChange {
        let path: String
        let source: ProjectFolder.File
        let target: ProjectFolder.File?
    }

    struct DirectoryChange {
        let folder: ProjectFolder
        let target: ProjectFolder?
    }

    var files: [FileChange] = []
    var directories: [DirectoryChange] = []
    var conflict: String?
    var bytes: Int64 { files.reduce(0) { $0 + ($1.source.bytes ?? 0) } }
    var count: Int { files.count + directories.count }
    let complete: Bool
    let workIndex: ProjectIndex
    let diskIndex: ProjectIndex?

    init(work: ProjectIndex, disk: ProjectIndex?) {
        workIndex = work
        diskIndex = disk
        complete = !work.root.incomplete && disk?.root.incomplete == false
        compare(work.root, disk?.root)
    }

    private mutating func compare(_ folder: ProjectFolder, _ target: ProjectFolder?) {
        let copies = Dictionary(uniqueKeysWithValues: (target?.files ?? []).map { ($0.name, $0) })
        let subfolders = Dictionary(uniqueKeysWithValues: (target?.children ?? []).map { ($0.name, $0) })
        let before = count
        for file in folder.files {
            let path = folder.id.isEmpty ? file.name : folder.id + "/" + file.name
            let copy = copies[file.name]
            if subfolders[file.name] != nil || (copy != nil && (file.bytes == nil) != (copy?.bytes == nil)) {
                conflict = path
            }
            if copy == nil || file.bytes != copy?.bytes || file.digest != copy?.digest ||
                file.modified != copy?.modified || file.created != copy?.created {
                files.append(FileChange(path: path, source: file, target: copy))
            }
        }
        for child in folder.children {
            if copies[child.name] != nil { conflict = child.id }
            compare(child, subfolders[child.name])
        }
        if !folder.id.isEmpty && (count != before || target == nil || folder.modified != target?.modified || folder.created != target?.created) {
            directories.append(DirectoryChange(folder: folder, target: target))
        }
    }

    func apply(source: URL, target: URL, verify: () throws -> Void, progress: (Int, Int) throws -> Void) throws {
        guard complete else { throw WorkflowError("De scan is onvolledig. Scan de werkmap en SSD opnieuw.") }
        if let conflict { throw WorkflowError("Bestand/map-conflict bij " + conflict + ".") }
        var timestamps: [String: FileTimes] = [:]
        var destinationIDs: [String: String] = [:]
        try progress(0, count)
        // The comparison collects children before parents. Create parents first.
        for change in directories.reversed() {
            try verify()
            let path = change.folder.id
            let input = try ArchiveFiles.item(path, under: source)
            let out = try ArchiveFiles.item(path, under: target)
            let times = try FileTimes(input)
            guard times.info.st_mode & S_IFMT == S_IFDIR, times.modified == change.folder.modified,
                  times.created == change.folder.created, times.nodeID == change.folder.directoryIdentity else { throw stale(path) }
            timestamps[path] = times
            if let expected = change.target {
                let existing = try FileTimes(out)
                guard existing.info.st_mode & S_IFMT == S_IFDIR, existing.nodeID == expected.directoryIdentity,
                      existing.modified == expected.modified else { throw stale(path) }
                destinationIDs[path] = existing.nodeID
            } else {
                guard mkdir(out.path, 0o777) == 0 else { throw stale(path) }
                destinationIDs[path] = try FileTimes(out).nodeID
            }
        }
        for (i, change) in files.enumerated() {
            let input = source.appendingPathComponent(change.path)
            let out = target.appendingPathComponent(change.path)
            try ArchiveFiles.checkedCopy(input, to: out) {
                try verify()
                // Recheck parents, leaves and destination before publishing, including when
                // a scanned file has been replaced by a symlink or a new file has appeared.
                let parent = (change.path as NSString).deletingLastPathComponent
                if !parent.isEmpty {
                    let localParent = try ArchiveFiles.item(parent, under: source)
                    let diskParent = try ArchiveFiles.item(parent, under: target)
                    guard try FileTimes(localParent).nodeID == timestamps[parent]?.nodeID,
                          try FileTimes(diskParent).nodeID == destinationIDs[parent] else { throw stale(parent) }
                }
                guard try FileTimes(input).cacheKey == change.source.identity else { throw stale(change.path) }
                if let expected = change.target {
                    guard try FileTimes(out).cacheKey == expected.identity else { throw stale(change.path) }
                } else {
                    var info = stat()
                    guard lstat(out.path, &info) != 0, errno == ENOENT else { throw stale(change.path) }
                }
            }
            try progress(i + 1, count)
        }
        for (i, change) in directories.enumerated() {
            try verify()
            let path = change.folder.id
            let out = try ArchiveFiles.item(path, under: target)
            if let times = timestamps[path] {
                let latest = try FileTimes(ArchiveFiles.item(path, under: source))
                guard latest.cacheKey == times.cacheKey else { throw stale(path) }
                let current = try FileTimes(out)
                guard current.nodeID == destinationIDs[path] else { throw stale(path) }
                if current.modified != times.modified || current.created != times.created { try times.apply(to: out.path) }
            }
            try progress(files.count + i + 1, count)
        }
    }

    private func stale(_ path: String) -> WorkflowError {
        WorkflowError("Gewijzigd sinds de scan: " + path + ". Een nieuwe scan is nodig.")
    }
}
