import Foundation
@main
struct WorkflowTests {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let disk = root.appendingPathComponent("ssd")
        let data = root.appendingPathComponent("data")
        let alias = root.appendingPathComponent("externeSSD")
        try fm.createDirectory(at: disk.appendingPathComponent("karen/a"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data("origineel".utf8).write(to: disk.appendingPathComponent("karen/a/werk"))
        let resource = Data("resourcefork".utf8)
        let resourceResult = resource.withUnsafeBytes {
            setxattr(disk.appendingPathComponent("karen/a/werk").path, "com.apple.ResourceFork",
                     $0.baseAddress, resource.count, 0, 0)
        }
        precondition(resourceResult == 0)
        try fm.createSymbolicLink(at: data, withDestinationURL: disk)
        var config = WorkflowConfig()
        config.archiveEnabled = true
        config.volumeID = "testdisk"
        config.diskHint = disk.path
        config.dataPath = data.path
        config.aliasPath = alias.path
        func engine(_ value: WorkflowConfig) -> ArchiveWorkflow {
            ArchiveWorkflow(config: value, disk: disk, validate: {}, journalRoot: root.appendingPathComponent("journals")) { _,_,_ in }
        }
        let id = UUID()
        try engine(config).archive(paths: ["karen/a"], id: id)
        precondition(!fm.fileExists(atPath: disk.appendingPathComponent("karen/a").path))
        precondition(fm.fileExists(atPath: disk.appendingPathComponent("archief/karen/a/werk").path))
        try engine(config).archive(paths: ["karen/a"], id: id)
        try engine(config).restore(paths: ["karen/a"], id: UUID())
        config = try engine(config).migrate(id: UUID())
        precondition(config.phase == .local)
        let attrs = try fm.attributesOfItem(atPath: data.path)
        precondition(attrs[.type] as? FileAttributeType == .typeDirectory)
        precondition(alias.resolvingSymlinksInPath().path == disk.path)
        let forkSize = getxattr(data.appendingPathComponent("karen/a/werk").path,
                               "com.apple.ResourceFork", nil, 0, 0, 0)
        precondition(forkSize == resource.count)
        try Data("nieuw".utf8).write(to: data.appendingPathComponent("karen/a/werk"))
        try engine(config).sync()
        let copied = try String(contentsOf: disk.appendingPathComponent("karen/a/werk"), encoding: .utf8)
        precondition(copied == "nieuw")
        let noChanges = ArchiveFiles.pending(
            source: try ArchiveInventory.scan(data, excludingArchive: true),
            target: try ArchiveInventory.scan(disk, excludingArchive: true))
        precondition(noChanges.files == 0)
        try fm.createDirectory(at: data.appendingPathComponent("lege-map"), withIntermediateDirectories: true)
        try engine(config).sync()
        precondition(fm.fileExists(atPath: disk.appendingPathComponent("lege-map").path))
        try Data("bewaren".utf8).write(to: data.appendingPathComponent("bewaren"))
        try engine(config).sync()
        try fm.removeItem(at: data.appendingPathComponent("bewaren"))
        try engine(config).sync()
        precondition(fm.fileExists(atPath: disk.appendingPathComponent("bewaren").path))
        let interrupted = UUID()
        var interruptedOnce = false
        let failing = ArchiveWorkflow(config: config, disk: disk, validate: {
            if fm.fileExists(atPath: disk.appendingPathComponent("archief/karen/a").path) && !interruptedOnce {
                interruptedOnce = true
                throw WorkflowError("Testonderbreking")
            }
        }, journalRoot: root.appendingPathComponent("journals")) { _,_,_ in }
        do {
            try failing.archive(paths: ["karen/a"], id: interrupted)
            fatalError("Onderbreking niet gezien")
        } catch {}
        precondition(fm.fileExists(atPath: data.appendingPathComponent("karen/a/werk").path))
        try engine(config).archive(paths: ["karen/a"], id: interrupted)
        precondition(!fm.fileExists(atPath: data.appendingPathComponent("karen/a").path))
        try engine(config).restore(paths: ["karen/a"], id: UUID())
        let restored = try String(contentsOf: data.appendingPathComponent("karen/a/werk"), encoding: .utf8)
        precondition(restored == "nieuw")
        // Volume housekeeping names are valid user data inside an archived project.
        let hidden = data.appendingPathComponent("Ontwerp/.TemporaryItems/proef.txt")
        try fm.createDirectory(at: hidden.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("originele proef".utf8).write(to: hidden)
        let hiddenArchive = disk.appendingPathComponent("archief/Ontwerp/.TemporaryItems/proef.txt")
        try engine(config).archive(paths: ["Ontwerp"], id: UUID())
        let savedProof = try Data(contentsOf: hiddenArchive)
        precondition(savedProof == Data("originele proef".utf8))
        try engine(config).restore(paths: ["Ontwerp"], id: UUID())
        let restoredProof = try Data(contentsOf: hidden)
        precondition(restoredProof == savedProof)
        // Archive a child, then its parent; restore the child and then its remaining parent.
        try fm.createDirectory(at: data.appendingPathComponent("karen/b"), withIntermediateDirectories: true)
        try Data("tweede project".utf8).write(to: data.appendingPathComponent("karen/b/werk"))
        try engine(config).sync()
        try engine(config).archive(paths: ["karen/a"], id: UUID())
        try engine(config).archive(paths: ["karen"], id: UUID())
        precondition(!fm.fileExists(atPath: data.appendingPathComponent("karen").path))
        precondition(fm.fileExists(atPath: disk.appendingPathComponent("archief/karen/a/werk").path))
        precondition(fm.fileExists(atPath: disk.appendingPathComponent("archief/karen/b/werk").path))
        try engine(config).restore(paths: ["karen/a"], id: UUID())
        try Data("lokaal nieuwer".utf8).write(to: data.appendingPathComponent("karen/a/werk"))
        try engine(config).restore(paths: ["karen"], id: UUID())
        let newer = try String(contentsOf: data.appendingPathComponent("karen/a/werk"), encoding: .utf8)
        precondition(newer == "lokaal nieuwer")
        precondition(fm.fileExists(atPath: data.appendingPathComponent("karen/b/werk").path))
        // A stale migration must rescan instead of publishing its old local copy.
        let secondDisk = root.appendingPathComponent("second-ssd")
        let secondData = root.appendingPathComponent("second-data")
        let blockedAlias = root.appendingPathComponent("blocked-alias")
        try fm.createDirectory(at: secondDisk, withIntermediateDirectories: false)
        try fm.createDirectory(at: blockedAlias, withIntermediateDirectories: false)
        try Data("voor".utf8).write(to: secondDisk.appendingPathComponent("werk"))
        try fm.createSymbolicLink(at: secondData, withDestinationURL: secondDisk)
        var second = config
        second.phase = .ssd
        second.dataPath = secondData.path
        second.aliasPath = blockedAlias.path
        let migrationID = UUID()
        func secondEngine() -> ArchiveWorkflow {
            ArchiveWorkflow(config: second, disk: secondDisk, validate: {}, journalRoot: root.appendingPathComponent("second-journals")) { _,_,_ in }
        }
        do {
            _ = try secondEngine().migrate(id: migrationID)
            fatalError("Bestaande aliaskoppeling niet beschermd")
        } catch {}
        try Data("na onderbreking".utf8).write(to: secondDisk.appendingPathComponent("werk"))
        try fm.removeItem(at: blockedAlias)
        do {
            _ = try secondEngine().migrate(id: migrationID)
            fatalError("Verouderde migratiekopie geaccepteerd")
        } catch {}
        _ = try secondEngine().migrate(id: migrationID)
        let latest = try String(contentsOf: secondData.appendingPathComponent("werk"), encoding: .utf8)
        precondition(latest == "na onderbreking")
        // Selection updates preserve a concurrent writer's changes.
        let rules = root.appendingPathComponent("rules.json")
        _ = try ProjectStore.update(ArchiveSelection.self, at: rules, fallback: .init()) { $0.paths.insert("a") }
        _ = try ProjectStore.update(ArchiveSelection.self, at: rules, fallback: .init()) { $0.paths.insert("b") }
        let saved = try ProjectStore.read(ArchiveSelection.self, from: rules)!
        precondition(saved.paths == ["a", "b"])
        do { try ArchiveFiles.relative("../fout"); fatalError("Onveilig pad") } catch {}
        let input = root.appendingPathComponent("tijden-bron")
        let output = root.appendingPathComponent("tijden-kopie")
        let project = input.appendingPathComponent("Project")
        let empty = project.appendingPathComponent("Leeg")
        let art = project.appendingPathComponent("Ontwerp")
        try fm.createDirectory(at: empty, withIntermediateDirectories: true)
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        try Data("versie-A".utf8).write(to: art)
        try fm.createSymbolicLink(atPath: project.appendingPathComponent("Koppeling").path, withDestinationPath: "Ontwerp")
        let originalDate = Date(timeIntervalSince1970: 1_600_000_000)
        for url in [empty, art, project] {
            try fm.setAttributes([.creationDate: originalDate.addingTimeInterval(-86400), .modificationDate: originalDate], ofItemAtPath: url.path)
        }
        try ArchiveFiles.sync(input, to: output, exact: true, verifyDisk: {}) { _, _ in }
        for path in ["Project", "Project/Leeg", "Project/Ontwerp", "Project/Koppeling"] {
            let from = try FileTimes(input.appendingPathComponent(path))
            let to = try FileTimes(output.appendingPathComponent(path))
            precondition(from.modified == to.modified && from.created == to.created)
        }
        let original = try ProjectIndex.scan(source: input, verifyContents: true)
        let replica = try ProjectIndex.scan(source: output, verifyContents: true)
        let equal = ProjectLocations(work: original.root, disk: replica.root, archive: nil)!
        precondition(equal.comparison == .identical && equal.children.first?.comparison == .identical)
        let copyFile = output.appendingPathComponent("Project/Ontwerp")
        let before = try FileTimes(copyFile)
        try Data("versie-B".utf8).write(to: copyFile)
        try before.apply(to: copyFile.path)
        let altered = try ProjectIndex.scan(source: output, verifyContents: true, previous: replica)
        precondition(ProjectLocations(work: original.root, disk: altered.root, archive: nil)?.comparison == .different)
        precondition(altered.root.changedSinceScan == true && altered.root.children.first?.changedSinceScan == true)
        var differences = Set<String>()
        original.root.contentDifferences(from: altered.root, into: &differences)
        precondition(differences == ["Project/Ontwerp"])
        try ArchiveFiles.sync(input, to: output, contentDifferences: differences, verifyDisk: {}) { _, _ in }
        let repaired = try ProjectIndex.scan(source: output, verifyContents: true, previous: altered)
        precondition(ProjectLocations(work: original.root, disk: repaired.root, archive: nil)?.comparison == .identical)
        let selectionURL = root.appendingPathComponent("heropenen.json")
        try ProjectStore.write(ArchiveSelection(paths: ["Project/Leeg", "Project/Ontwerp"]), to: selectionURL)
        let selection = try ProjectStore.read(ArchiveSelection.self, from: selectionURL)!
        let plan = ArchiveTotals(root: original.root, selection: selection)
        precondition(plan.partialPaths.contains("Project") && plan.bytes == 8)
        print("Tijdstempels, inhoudsvergelijking na scan, herstelde wijzigingstijd en gedeeltelijke selectie na heropenen geslaagd.")
        print("GESLAAGD: SSD-move, herstart, restore, migratie, sync, lege mappen, behoud verwijderde SSD-data, onderbreking, hervatten, verouderde migratie en gelijktijdige keuzes.")
    }
}
