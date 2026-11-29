import AppKit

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
            guard try ProjectStore.read(WorkflowConfig.self, from: WorkflowConfig.url)?.dataPath == local.path else {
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

    static func toggleDisk() throws {
        try WorkflowStore.locked {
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
