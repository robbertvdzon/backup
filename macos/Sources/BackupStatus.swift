import Foundation

enum FolderStatus: Equatable {
    case unavailable
    case missing
    case notDirectory
    case unreadable
    case empty
    case present

    static func inspect(_ url: URL) -> Self {
        let manager = FileManager.default
        do {
            let currentURL = URL(fileURLWithPath: url.path)
            let values = try currentURL.resourceValues(forKeys: [.isDirectoryKey])
            guard values.isDirectory == true else { return .notDirectory }
            let entries = try manager.contentsOfDirectory(
                at: currentURL, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            )
            return entries.isEmpty ? .empty : .present
        } catch {
            let error = error as NSError
            if error.domain == NSCocoaErrorDomain &&
                [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                return .missing
            }
            return .unreadable
        }
    }
}

struct BackupStatus: Equatable {
    var workFolder: FolderStatus
    var externalBackup: FolderStatus

    static func inspect(workFolder: URL, volume: URL?, backupFolder: URL) -> Self {
        Self(
            workFolder: .inspect(workFolder),
            externalBackup: volume == nil ? .unavailable : .inspect(backupFolder)
        )
    }
}

enum WorkFolderSize: Equatable {
    case bytes(Int64)
    case unavailable

    static func measure(_ folder: URL) -> Self {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        var readFailed = false
        guard let entries = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: Array(keys),
            errorHandler: { _, _ in
                readFailed = true
                return false
            }
        ) else { return .unavailable }

        var total: Int64 = 0
        for case let file as URL in entries {
            if Task.isCancelled { return .unavailable }
            guard let values = try? file.resourceValues(forKeys: keys) else { return .unavailable }
            guard values.isRegularFile == true else { continue }
            guard let size = values.fileSize else { return .unavailable }
            let (next, overflow) = total.addingReportingOverflow(Int64(size))
            guard !overflow else { return .unavailable }
            total = next
        }
        return readFailed ? .unavailable : .bytes(total)
    }
}

struct BackupLocations {
    static var defaultWorkPath: String {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("werkmap").path
    }

    let workFolder: URL
    let volume: URL?
    let backupFolder: URL

    static func resolve(workPath: String, volumeID: String, volumeName: String) -> Self {
        let volume = (FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeUUIDStringKey],
            options: []
        ) ?? []).first { url in
            if !volumeID.isEmpty {
                return (try? url.resourceValues(forKeys: [.volumeUUIDStringKey]))?
                    .volumeUUIDString == volumeID
            }
            return url.deletingLastPathComponent().path == "/Volumes" &&
                url.lastPathComponent == volumeName
        }
        let expectedVolume = URL(fileURLWithPath: "/Volumes", isDirectory: true)
            .appendingPathComponent(volumeName, isDirectory: true)
        return Self(
            workFolder: URL(fileURLWithPath: workPath, isDirectory: true),
            volume: volume,
            backupFolder: (volume ?? expectedVolume)
                .appendingPathComponent("werkmap-backup", isDirectory: true)
        )
    }
}
