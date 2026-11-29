import AppKit

/// Device and inode identify a chosen directory even on case-insensitive volumes.
struct TestDirectoryID: Codable, Equatable {
    let device: UInt64
    let inode: UInt64

    init(_ url: URL, followingLinks: Bool = false) throws {
        var info = stat()
        let status = followingLinks ? stat(url.path, &info) : lstat(url.path, &info)
        guard status == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw WorkflowError("Kies een bestaande map: " + url.path)
        }
        device = UInt64(UInt32(bitPattern: info.st_dev))
        inode = UInt64(info.st_ino)
    }
}

struct TestFolderPair: Codable, Equatable {
    let diskID: TestDirectoryID
    var workID: TestDirectoryID
    var connected = true
    var automaticSync = false
}

enum TestWorkspace {
    static let disk = AppFiles.testRoot.appendingPathComponent("Test-SSD", isDirectory: true)
    static let detached = AppFiles.testRoot.appendingPathComponent("Test-SSD (losgekoppeld)", isDirectory: true)
    static let local = AppFiles.testRoot.appendingPathComponent("data", isDirectory: true)
    static let alias = AppFiles.testRoot.appendingPathComponent("externeSSD")
    private static let owner = ".archief-testomgeving"
    private static let fm = FileManager.default

    // Uncompressed artwork gives the rehearsal a real, reproducible space budget.
    private static func poster(variant: Int) throws -> Data {
        let side = 300
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: side * 3, bitsPerPixel: 24),
              let bytes = bitmap.bitmapData else { throw CocoaError(.fileWriteUnknown) }
        let palette: [[UInt8]] = [[31, 72, 70], [246, 221, 172], [219, 109, 76], [100, 150, 148]]
        for y in 0..<side {
            for x in 0..<side {
                let radius = hypot(Double(x - 55), Double(y - 210))
                let color = palette[(Int(radius / 44) + variant) % palette.count]
                let pixel = (y * side + x) * 3
                for channel in 0..<3 { bytes[pixel + channel] = color[channel] }
            }
        }
        guard let data = bitmap.tiffRepresentation(using: .none, factor: 0) else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    static func validate(_ config: WorkflowConfig) throws {
        if let pair = config.testFolders {
            guard AppFiles.testing, pair.connected,
                  try TestDirectoryID(URL(fileURLWithPath: config.diskHint)) == pair.diskID else {
                throw WorkflowError("De gekozen testmappen zijn niet gekoppeld of zijn vervangen.")
            }
            if config.phase == .local, try TestDirectoryID(URL(fileURLWithPath: config.dataPath)) != pair.workID {
                throw WorkflowError("De lokale testwerkmap is vervangen.")
            }
            return
        }
        guard AppFiles.testing, config.diskHint == disk.path, config.dataPath == local.path,
              config.aliasPath == alias.path,
              disk.resolvingSymlinksInPath().standardizedFileURL.path == disk.standardizedFileURL.path,
              try ProjectStore.read(String.self, from: AppFiles.directory.appendingPathComponent("testdisk.json")) == config.volumeID,
              fm.fileExists(atPath: disk.path) else {
            throw WorkflowError("Koppel de test-SSD om verder te gaan.")
        }
    }

    static func prepare() throws {
        guard AppFiles.testing else { throw WorkflowError("Open eerst de testomgeving.") }
        let root = AppFiles.testRoot
        if fm.fileExists(atPath: root.path) {
            guard root.resolvingSymlinksInPath().path == root.standardizedFileURL.path,
                  try String(contentsOf: root.appendingPathComponent(owner), encoding: .utf8) == owner else {
                throw WorkflowError("Deze map is geen testomgeving van Archief.")
            }
            guard let saved = try ProjectStore.read(WorkflowConfig.self, from: WorkflowConfig.url),
                  saved.testFolders != nil || saved.dataPath == local.path else {
                throw WorkflowError("De instellingen van de testomgeving ontbreken.")
            }
            return
        }
        // Publish the complete fixture at once, including its final (absolute) symlink target.
        let temp = root.deletingLastPathComponent().appendingPathComponent(".archief-test-" + UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        try Data(owner.utf8).write(to: temp.appendingPathComponent(owner))
        let files = temp.appendingPathComponent(disk.lastPathComponent)
        for (path, content) in [("Atelier/Huisstijl/Briefing.txt", "Ontwerp een nieuwe huisstijl."),
                                ("Muziekschool/Voorjaarsconcert/Programma.txt", "Piano · viool · zang"),
                                ("Muziekschool/Zomerconcert/Notities.txt", "Eerste repetitie in juni."),
                                ("Affiches/Jaaroverzicht.txt", "Overzicht van de affiches.")] {
            let file = files.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: file)
        }
        for (variant, folder) in ["Atelier/Huisstijl", "Muziekschool/Voorjaarsconcert", "Muziekschool/Zomerconcert"].enumerated() {
            try poster(variant: variant).write(to: files.appendingPathComponent(folder + "/Affiche.tiff"))
        }
        try fm.createSymbolicLink(at: temp.appendingPathComponent("data"), withDestinationURL: disk)
        var config = WorkflowConfig()
        config.volumeID = UUID().uuidString
        config.diskHint = disk.path
        config.dataPath = local.path
        config.aliasPath = alias.path
        let status = temp.appendingPathComponent("Status")
        try ProjectStore.write(config.volumeID, to: status.appendingPathComponent("testdisk.json"))
        try ProjectStore.write(config, to: status.appendingPathComponent(WorkflowConfig.url.lastPathComponent))
        try fm.moveItem(at: temp, to: root)
    }

    static func chooseFolders(ssd: URL, work: URL) throws {
        guard AppFiles.testing else { throw WorkflowError("Open eerst de testomgeving.") }
        guard ssd.standardizedFileURL.path != work.standardizedFileURL.path else {
            throw WorkflowError("Kies het pad van de SSD en het eigen pad van de werkmap.")
        }
        let ssd = ssd.resolvingSymlinksInPath().standardizedFileURL
        let target = work.resolvingSymlinksInPath().standardizedFileURL
        let pair = try TestFolderPair(diskID: TestDirectoryID(ssd), workID: TestDirectoryID(target))
        let linked = pair.diskID == pair.workID && (try? fm.destinationOfSymbolicLink(atPath: work.path)) != nil
        // Resolve the parent, retaining the final symlink that migration will replace.
        let work = linked ? work.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
            .appendingPathComponent(work.lastPathComponent) : target

        func ancestors(_ url: URL) throws -> [TestDirectoryID] {
            var current = url
            var ids: [TestDirectoryID] = []
            while true {
                if fm.fileExists(atPath: current.path) { ids.append(try TestDirectoryID(current, followingLinks: true)) }
                if current.path == "/" { return ids }
                current = URL(fileURLWithPath: (current.path as NSString).deletingLastPathComponent, isDirectory: true)
            }
        }

        let ssdAncestors = try ancestors(ssd)
        let workAncestors = try ancestors(linked ? work.deletingLastPathComponent() : work)
        guard (linked || !ssdAncestors.contains(pair.workID)), !workAncestors.contains(pair.diskID) else {
            throw WorkflowError("Kies twee afzonderlijke mappen die niet in elkaar liggen.")
        }
        for managed in [AppFiles.testRoot, AppFiles.productionDirectory] {
            let protected = try ancestors(managed)
            let managedID = try? TestDirectoryID(managed)
            guard !protected.contains(pair.diskID), !protected.contains(pair.workID),
                  managedID.map({ !ssdAncestors.contains($0) && !workAncestors.contains($0) }) ?? true else {
                throw WorkflowError("Kies mappen buiten de appgegevens van Archief.")
            }
        }

        try WorkflowStore.locked {
            let current = try WorkflowStore.config()
            if current.diskHint == ssd.path, current.dataPath == work.path, current.testFolders?.diskID == pair.diskID,
               current.testFolders?.workID == pair.workID, current.phase == (linked ? .ssd : .local) { return }
            let failed = WorkflowCommand.directory.appendingPathComponent("failed")
            let failures = fm.fileExists(atPath: failed.path) ? try fm.contentsOfDirectory(atPath: failed.path) : []
            guard WorkflowStore.queued().isEmpty, failures.isEmpty else {
                throw WorkflowError("Rond eerst de openstaande testopdrachten af.")
            }
            var updated = WorkflowConfig()
            updated.phase = linked ? .ssd : .local
            updated.diskHint = ssd.path
            updated.dataPath = work.path
            updated.volumeID = "testmap-" + String(pair.diskID.device) + "-" + String(pair.diskID.inode)
            updated.testFolders = pair
            try ProjectStore.write(updated, to: WorkflowConfig.url)
        }
    }

    static func toggleDisk() throws {
        try WorkflowStore.locked {
            var config = try WorkflowStore.config()
            if config.testFolders != nil {
                config.testFolders?.connected.toggle()
                if config.testFolders?.connected == true { try validate(config) }
                // Connectivity never invalidates already confirmed work.
                try ProjectStore.write(config, to: WorkflowConfig.url)
                return
            }
            let connected = fm.fileExists(atPath: disk.path)
            try fm.moveItem(at: connected ? disk : detached, to: connected ? detached : disk)
        }
    }

    static func reset() throws {
        try prepare()
        let old = AppFiles.testRoot.deletingLastPathComponent().appendingPathComponent(".archief-vorige-test-" + UUID().uuidString)
        try fm.moveItem(at: AppFiles.testRoot, to: old)
        do { try prepare() } catch {
            try fm.moveItem(at: old, to: AppFiles.testRoot)
            throw error
        }
        try fm.removeItem(at: old)
    }
}
