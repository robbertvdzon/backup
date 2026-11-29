import CryptoKit
import Foundation

struct WorkflowJournal: Codable {
    var stage = "prepared"
    var inode: UInt64?
    var expected: [String: String]?
    var temporary: String?
    var merging: Bool?
}

final class ArchiveWorkflow {
    let config: WorkflowConfig
    let disk: URL
    let validate: () throws -> Void
    let report: (String, Int, Int) throws -> Void
    let fm = FileManager.default
    private let journalRoot: URL

    init(config: WorkflowConfig, disk: URL, validate: @escaping () throws -> Void,
         journalRoot: URL = AppFiles.directory.appendingPathComponent("journals"),
         report: @escaping (String, Int, Int) throws -> Void) {
        self.config = config
        self.disk = disk.resolvingSymlinksInPath().standardizedFileURL
        self.validate = validate
        self.report = report
        self.journalRoot = journalRoot
    }

    var local: URL { URL(fileURLWithPath: config.dataPath, isDirectory: true) }
    var archive: URL { disk.appendingPathComponent("archief", isDirectory: true) }

    private func journalURL(_ id: UUID, path: String) -> URL {
        let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return journalRoot.appendingPathComponent(id.uuidString + "-" + digest + ".json")
    }

    private func fingerprints(_ url: URL, excludingArchive: Bool = false) throws -> [String: String] {
        try ArchiveFiles.fingerprints(url, excludingArchive: excludingArchive) { done, total in
            try self.report("Bestandsinhoud controleren", done, total)
        }
    }

    private func inode(_ url: URL) throws -> UInt64 {
        guard let value = try fm.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber else {
            throw WorkflowError("Bestandsidentiteit kon niet worden gelezen.")
        }
        return value.uint64Value
    }

    private func absent(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) != 0 && errno == ENOENT
    }

    private func directory(_ url: URL) throws {
        let attrs = try fm.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory else {
            throw WorkflowError("De geselecteerde locatie moet een echte map zijn.")
        }
    }

    private func move(_ source: URL, to target: URL) throws {
        try validate()
        try ArchiveFiles.ensureParents(of: target, under: target.path.hasPrefix(archive.path + "/") ? archive :
                                        target.path.hasPrefix(disk.path + "/") ? disk :
                                        URL(fileURLWithPath: config.dataPath).deletingLastPathComponent())
        guard renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            throw WorkflowError("Verplaatsen gestopt: " + String(cString: strerror(errno)) + " (" + target.path + ")")
        }
    }

    // Only colliding directory containers are walked; whole disjoint subtrees use rename.
    private func mergeMove(_ source: URL, to target: URL) throws {
        if !fm.fileExists(atPath: target.path) {
            try move(source, to: target)
            return
        }
        try directory(source)
        try directory(target)
        let sourceTimes = try FileTimes(source)
        for child in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
            let out = target.appendingPathComponent(child.lastPathComponent)
            try validate()
            if !fm.fileExists(atPath: out.path) {
                try move(child, to: out)
            } else {
                let inputType = try fm.attributesOfItem(atPath: child.path)[.type] as? FileAttributeType
                let outputType = try fm.attributesOfItem(atPath: out.path)[.type] as? FileAttributeType
                if inputType == .typeDirectory && outputType == .typeDirectory {
                    try mergeMove(child, to: out)
                } else if inputType == .typeRegular && outputType == .typeRegular {
                    guard try ArchiveFiles.digest(child) == ArchiveFiles.digest(out) else {
                        throw WorkflowError("Er bestaat al een afwijkend bestand op " + out.path + ". Beide kopieën zijn behouden.")
                    }
                    try validate()
                    try FileTimes(child).apply(to: out.path)
                    try fm.removeItem(at: child)
                } else {
                    throw WorkflowError("Er bestaat al een afwijkend bestand op " + out.path + ". Beide kopieën zijn behouden.")
                }
            }
        }
        try validate()
        try sourceTimes.apply(to: target.path)
        guard rmdir(source.path) == 0 else {
            throw WorkflowError("De bronmap is tijdens het verplaatsen veranderd. Probeer opnieuw.")
        }
    }

    private func prepareArchive() throws {
        try validate()
        let marker = archive.appendingPathComponent(".werkmap-archief.json")
        if fm.fileExists(atPath: archive.path) {
            try directory(archive)
            if let owner = try ProjectStore.read(String.self, from: marker) {
                guard owner == config.volumeID else { throw WorkflowError("De archiefmap hoort bij een andere SSD.") }
            } else {
                guard try fm.contentsOfDirectory(atPath: archive.path).isEmpty else {
                    throw WorkflowError("Hernoem de bestaande map archief eerst naar archief1.")
                }
                try ProjectStore.write(config.volumeID, to: marker)
            }
        } else {
            try fm.createDirectory(at: archive, withIntermediateDirectories: false)
            try ProjectStore.write(config.volumeID, to: marker)
        }
    }

    func sync(plan: WorkSyncPlan? = nil) throws {
        guard config.phase == .local else { throw WorkflowError("Synchroniseren begint na de migratie naar lokaal werken.") }
        try directory(local)
        try validate()
        let localVolume = try local.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        guard localVolume != config.volumeID else { throw WorkflowError("De werkmap staat nog op de SSD.") }
        try report("Synchroniseren", 0, 0)
        let currentPlan: WorkSyncPlan
        if let plan { currentPlan = plan }
        else {
            let work = try ProjectIndex.scan(source: local, excluding: ["archief"], verifyContents: true)
            let mirror = try ProjectIndex.scan(source: disk, excluding: ["archief"], verifyContents: true)
            currentPlan = WorkSyncPlan(work: work, disk: mirror)
        }
        try currentPlan.apply(source: local, target: disk, verify: validate) { try self.report("Synchroniseren", $0, $1) }
    }

    func archive(paths: [String], id: UUID) throws {
        guard config.archiveEnabled else { throw WorkflowError("Schakel archiveren eerst expliciet in.") }
        if config.phase == .ssd && local.resolvingSymlinksInPath().standardizedFileURL.path != disk.path {
            throw WorkflowError("~/data verwijst niet naar de ingestelde SSD.")
        }
        try prepareArchive()
        let roots = ArchiveSelection(paths: Set(paths)).roots.sorted()
        for (number, path) in roots.enumerated() {
            try ArchiveFiles.relative(path)
            try report("Archiveren: " + path, number, roots.count)
            let file = journalURL(id, path: path)
            var journal = try ProjectStore.read(WorkflowJournal.self, from: file) ?? WorkflowJournal()
            if journal.stage == "done" { continue }
            let active = try ArchiveFiles.item(path, under: disk)
            let archived = try ArchiveFiles.item(path, under: archive)
            let source = try ArchiveFiles.item(path, under: local)
            if journal.stage == "prepared", journal.inode == nil, absent(source), absent(active),
               fm.fileExists(atPath: archived.path) {
                try validate()
                try directory(archived)
                journal.stage = "done"
                try ProjectStore.write(journal, to: file)
                continue
            }

            if journal.stage == "prepared" {
                if let saved = journal.inode,
                   !fm.fileExists(atPath: active.path), (try? inode(archived)) == saved {
                    journal.stage = "diskMoved"
                    try ProjectStore.write(journal, to: file)
                } else {
                    if fm.fileExists(atPath: archived.path) {
                        try directory(archived)
                        journal.merging = true
                    }
                    if config.phase == .local && (journal.merging != true || journal.inode == nil) {
                        try directory(local)
                        try directory(source)
                        try ArchiveFiles.ensureParents(of: active, under: disk)
                        if !fm.fileExists(atPath: active.path) {
                            try fm.createDirectory(at: active, withIntermediateDirectories: false)
                        }
                        try ArchiveFiles.sync(source, to: active, excludingArchive: false, verifyDisk: validate) { done, total in
                            try self.report("SSD bijwerken: " + path, done, total)
                        }
                        try report("Archiefkopie controleren", 0, 0)
                        journal.expected = try ArchiveFiles.verifyCopy(source, target: active, progress: report)
                    } else {
                        try directory(active)
                    }
                    journal.inode = try inode(journal.merging == true ? archived : active)
                    try ProjectStore.write(journal, to: file)
                    try mergeMove(active, to: archived)
                    journal.stage = "diskMoved"
                    try ProjectStore.write(journal, to: file)
                }
            }
            try validate()
            guard (try inode(archived)) == journal.inode else {
                throw WorkflowError("De archiefmap heeft een andere identiteit dan de lopende bewerking.")
            }

            if config.phase == .local {
                if journal.stage == "diskMoved" {
                    if fm.fileExists(atPath: source.path) {
                        // Retry after a change to the local copy: bring the archived copy up to date again.
                        try ArchiveFiles.sync(source, to: archived, excludingArchive: false, verifyDisk: validate) { done, total in
                            try self.report("Archief controleren: " + path, done, total)
                        }
                        try report("Archiefkopie controleren", 0, 0)
                        journal.expected = try ArchiveFiles.verifyCopy(source, target: archived, progress: report)
                        let temp = local.deletingLastPathComponent()
                            .appendingPathComponent(".werkmap-opruimen-" + id.uuidString + "-" + UUID().uuidString)
                        journal.temporary = temp.path
                        try ProjectStore.write(journal, to: file)
                        try move(source, to: temp)
                    } else if journal.temporary == nil {
                        throw WorkflowError("De lokale bron ontbreekt. Controleer deze bewerking in het log.")
                    }
                    journal.stage = "quarantined"
                    try ProjectStore.write(journal, to: file)
                }
                if journal.stage == "quarantined", let temporary = journal.temporary {
                    let temp = URL(fileURLWithPath: temporary)
                    if fm.fileExists(atPath: temp.path) {
                        guard let expected = journal.expected,
                              try fingerprints(temp) == expected else {
                            // Keep changed data on the internal disk and restore its working path where possible.
                            if !fm.fileExists(atPath: source.path) { try move(temp, to: source) }
                            journal.stage = "diskMoved"
                            journal.temporary = nil
                            try ProjectStore.write(journal, to: file)
                            throw WorkflowError("De lokale map veranderde tijdens archiveren. De werkmap is behouden; probeer opnieuw.")
                        }
                        let verified = try fingerprints(archived)
                        guard journal.expected!.allSatisfy({ verified[$0.key] == $0.value }) else {
                            throw WorkflowError("Archiefcontrole mislukt. De lokale kopie is behouden op " + temporary)
                        }
                        try validate()
                        try fm.removeItem(at: temp)
                    }
                }
            }
            journal.stage = "done"
            try ProjectStore.write(journal, to: file)
        }
        try report("Archiveren voltooid", roots.count, roots.count)
    }

    func restore(paths: [String], id: UUID) throws {
        guard config.archiveEnabled else { throw WorkflowError("Schakel archiveren eerst in.") }
        if config.phase == .ssd && local.resolvingSymlinksInPath().standardizedFileURL.path != disk.path {
            throw WorkflowError("~/data verwijst niet naar de ingestelde SSD.")
        }
        try prepareArchive()
        let roots = ArchiveSelection(paths: Set(paths)).roots.sorted()
        for path in roots {
            let file = journalURL(id, path: "restore/" + path)
            var journal = try ProjectStore.read(WorkflowJournal.self, from: file) ?? WorkflowJournal()
            if journal.stage == "done" { continue }
            let archived = try ArchiveFiles.item(path, under: archive)
            let active = try ArchiveFiles.item(path, under: disk)
            if journal.stage == "prepared", journal.inode == nil, journal.temporary == nil,
               absent(archived), fm.fileExists(atPath: active.path) {
                try validate()
                try directory(active)
                if config.phase == .local { try directory(ArchiveFiles.item(path, under: local)) }
                journal.stage = "done"
                try ProjectStore.write(journal, to: file)
                continue
            }
            try report("Herstellen: " + path, 0, 0)
            if journal.stage == "prepared" {
                if let saved = journal.inode, !fm.fileExists(atPath: archived.path), (try? inode(active)) == saved {
                    journal.stage = "diskMoved"
                } else {
                    try directory(archived)
                    if config.phase == .local && journal.expected == nil {
                        try directory(local)
                        let staging = journal.temporary.map { URL(fileURLWithPath: $0) } ??
                            local.deletingLastPathComponent().appendingPathComponent(".werkmap-herstel-" + id.uuidString + "-" + UUID().uuidString)
                        if !fm.fileExists(atPath: staging.path) { try fm.createDirectory(at: staging, withIntermediateDirectories: false) }
                        journal.temporary = staging.path
                        try ProjectStore.write(journal, to: file)
                        try ArchiveFiles.sync(archived, to: staging, excludingArchive: false, exact: true, verifyDisk: validate) { done, total in
                            try self.report("Herstel voorbereiden: " + path, done, total)
                        }
                        try report("Herstelkopie controleren", 0, 0)
                        journal.expected = try ArchiveFiles.verifyCopy(archived, target: staging, progress: report)
                    }
                    if fm.fileExists(atPath: active.path) {
                        try directory(active)
                        journal.merging = true
                    }
                    journal.inode = try inode(journal.merging == true ? active : archived)
                    try ProjectStore.write(journal, to: file)
                    try mergeMove(archived, to: active)
                    journal.stage = "diskMoved"
                }
                try ProjectStore.write(journal, to: file)
            }
            guard (try inode(active)) == journal.inode else { throw WorkflowError("De herstelde map is intussen vervangen.") }
            if config.phase == .local {
                try directory(local)
                let target = try ArchiveFiles.item(path, under: local)
                guard let expected = journal.expected, let temporary = journal.temporary else {
                    throw WorkflowError("De voorbereide herstelkopie ontbreekt. Bekijk het bewerkingslog.")
                }
                let latest = try fingerprints(active)
                guard expected.allSatisfy({ latest[$0.key] == $0.value }) else {
                    throw WorkflowError("De SSD-map veranderde tijdens herstellen. De voorbereide lokale kopie is behouden.")
                }
                let staging = URL(fileURLWithPath: temporary)
                if fm.fileExists(atPath: staging.path) {
                    let available = try fingerprints(staging)
                    guard available.allSatisfy({ expected[$0.key] == $0.value }) else {
                        throw WorkflowError("De voorbereide herstelkopie is gewijzigd.")
                    }
                    try mergeMove(staging, to: target)
                }
                let published = try fingerprints(target)
                guard expected.allSatisfy({ published[$0.key] == $0.value }) else {
                    throw WorkflowError("De lokale herstelkopie is onvolledig. Bekijk het log.")
                }
            }
            journal.stage = "done"
            try ProjectStore.write(journal, to: file)
        }
    }

    func migrate(id: UUID) throws -> WorkflowConfig {
        try validate()
        let file = journalURL(id, path: "migration")
        var journal = try ProjectStore.read(WorkflowJournal.self, from: file) ?? WorkflowJournal()
        if config.phase == .local && journal.stage == "done" { return config }
        guard config.phase == .ssd, config.archiveEnabled else {
            throw WorkflowError("Archiveer eerst op de SSD voordat je lokaal gaat werken.")
        }
        func localConfig() throws -> WorkflowConfig {
            var updated = config
            updated.phase = .local
            if updated.testFolders != nil { updated.testFolders?.workID = try TestDirectoryID(local) }
            return updated
        }

        let staging = journal.temporary.map { URL(fileURLWithPath: $0) } ??
            local.deletingLastPathComponent().appendingPathComponent(".werkmap-migratie-" + id.uuidString)
        if journal.stage == "switching" || journal.stage == "done" {
            if (try? inode(local)) == journal.inode, (try? fm.attributesOfItem(atPath: local.path)[.type] as? FileAttributeType) == .typeDirectory {
                return try localConfig()
            }
        }
        if journal.stage != "switching" {
            let attrs = try fm.attributesOfItem(atPath: local.path)
            guard attrs[.type] as? FileAttributeType == .typeSymbolicLink,
                  local.resolvingSymlinksInPath().standardizedFileURL.path == disk.path else {
                throw WorkflowError("Voor migratie moet ~/data nog een symbolische link naar de SSD-hoofdmap zijn.")
            }
            let inventory = try ArchiveInventory.scan(disk, excludingArchive: true)
            guard inventory.bytes < config.workLimit else { throw WorkflowError("Archiveer eerst tot minder dan " + config.limitText + " overblijft.") }
            if !fm.fileExists(atPath: staging.path) {
                let free = try local.deletingLastPathComponent()
                    .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
                guard free > inventory.bytes + max(1_000_000_000, inventory.bytes / 20) else {
                    throw WorkflowError("Er is onvoldoende vrije interne ruimte voor de migratie.")
                }
                try fm.createDirectory(at: staging, withIntermediateDirectories: false)
            }
            journal.temporary = staging.path
            try ProjectStore.write(journal, to: file)
            try ArchiveFiles.sync(disk, to: staging, exact: true, verifyDisk: validate) { done, total in
                try self.report("Werkmap voorbereiden", done, total)
            }
            try report("Migratiekopie controleren", 0, 0)
            let expected = try fingerprints(disk, excludingArchive: true)
            guard try fingerprints(staging) == expected,
                  try fingerprints(disk, excludingArchive: true) == expected else {
                throw WorkflowError("De werkdata veranderde tijdens de migratie. Sluit projecten en probeer opnieuw.")
            }
            journal.inode = try inode(staging)
            journal.expected = nil
            journal.stage = "switching"
            try ProjectStore.write(journal, to: file)
        }
        if journal.stage == "switching" && fm.fileExists(atPath: staging.path) {
            try report("Migratiekopie afronden", 0, 0)
            let fresh = try fingerprints(disk, excludingArchive: true)
            guard try fingerprints(staging) == fresh,
                  try fingerprints(disk, excludingArchive: true) == fresh else {
                journal.stage = "prepared"
                try ProjectStore.write(journal, to: file)
                throw WorkflowError("De SSD is gewijzigd tijdens de onderbreking. Sluit projecten en probeer de migratie opnieuw.")
            }
        }
        if config.testFolders == nil {
            let alias = URL(fileURLWithPath: config.aliasPath)
            if let attrs = try? fm.attributesOfItem(atPath: alias.path) {
                guard attrs[.type] as? FileAttributeType == .typeSymbolicLink,
                      alias.resolvingSymlinksInPath().standardizedFileURL.path == disk.path else {
                    throw WorkflowError("~/externeSSD bestaat al en verwijst niet naar de gekozen SSD.")
                }
            } else {
                try fm.createSymbolicLink(at: alias, withDestinationURL: disk)
            }
        }
        try validate()
        if let attrs = try? fm.attributesOfItem(atPath: local.path) {
            guard attrs[.type] as? FileAttributeType == .typeSymbolicLink,
                  local.resolvingSymlinksInPath().standardizedFileURL.path == disk.path else {
                throw WorkflowError("De oorspronkelijke ~/data-koppeling is intussen gewijzigd.")
            }
            try fm.removeItem(at: local)
        }
        do {
            try move(staging, to: local)
        } catch {
            if !fm.fileExists(atPath: local.path) { try? fm.createSymbolicLink(at: local, withDestinationURL: disk) }
            throw error
        }
        journal.stage = "done"
        try ProjectStore.write(journal, to: file)
        return try localConfig()
    }
}
