import Foundation

@main
struct OfflineWorkflowTests {
    static func main() throws {
        let fm = FileManager.default
        let root = AppFiles.testRoot
        precondition(AppFiles.testing && !fm.fileExists(atPath: root.path))
        try TestWorkspace.prepare()
        var config = try WorkflowStore.config()
        precondition(config.dataPath == TestWorkspace.local.path && !config.archiveEnabled)
        config.archiveEnabled = true
        try WorkflowStore.save(config)
        var worker = WorkflowWorker()
        worker.step()
        let start = try ArchiveInventory.scan(TestWorkspace.disk)
        precondition(start.bytes > config.workLimit)
        let project = "Muziekschool/Zomerconcert"
        try TestWorkspace.toggleDisk()
        try WorkflowStore.enqueue(.archive, paths: [project])
        worker.step()
        precondition(WorkflowStore.queued().count == 1)
        try TestWorkspace.toggleDisk()
        worker.step()
        precondition(WorkflowStore.queued().isEmpty)
        try WorkflowStore.enqueue(.migrate)
        worker.step()
        config = try WorkflowStore.config()
        precondition(config.phase == .local)
        try TestWorkspace.toggleDisk()
        let index = try ProjectStore.read(ProjectIndex.self, from: WorkflowStore.archiveIndex)
        precondition(index?.root.children.first?.children.first?.id == project)
        try WorkflowStore.enqueue(.restore, paths: [project])
        worker = WorkflowWorker() // Reopen with the SSD still disconnected.
        worker.step()
        precondition(WorkflowStore.queued().count == 1)
        let note = TestWorkspace.local.appendingPathComponent("Nieuw.txt")
        try Data("offline gemaakt".utf8).write(to: note)
        worker.simulateMissedWeek()
        let overdue = WorkflowStore.state()
        precondition(overdue.lastReminder != nil && !overdue.reminderDue(at: Date()))
        precondition(overdue.reminderDue(at: Date().addingTimeInterval(86401)))
        try TestWorkspace.toggleDisk()
        worker.step()
        precondition(fm.fileExists(atPath: TestWorkspace.local.appendingPathComponent(project + "/Notities.txt").path))
        try WorkflowStore.enqueue(.sync)
        worker.step()
        let copied = try Data(contentsOf: TestWorkspace.disk.appendingPathComponent("Nieuw.txt"))
        precondition(copied == Data("offline gemaakt".utf8))
        precondition(!WorkflowStore.state().reminderDue(at: Date()))
        try TestWorkspace.reset()
        let fresh = try WorkflowStore.config()
        precondition(fresh.phase == .ssd && !fresh.archiveEnabled && fresh.volumeID != config.volumeID)
        precondition(!fm.fileExists(atPath: note.path) && WorkflowStore.queued().isEmpty && WorkflowStore.sessions().isEmpty)
        let customSSD = root.deletingLastPathComponent().appendingPathComponent("ssd")
        let customWork = root.deletingLastPathComponent().appendingPathComponent("work")
        try fm.createDirectory(at: customSSD, withIntermediateDirectories: false)
        try fm.createDirectory(at: customWork, withIntermediateDirectories: false)
        let sample = Data("eigen werk".utf8)
        try sample.write(to: customWork.appendingPathComponent("voorbeeld"))
        do {
            try TestWorkspace.chooseFolders(ssd: customWork, work: customWork)
            fatalError("Overlappende paden toegestaan")
        } catch {}
        let nested = customWork.appendingPathComponent("nested")
        try fm.createDirectory(at: nested, withIntermediateDirectories: false)
        let link = root.deletingLastPathComponent().appendingPathComponent("alias")
        try fm.createSymbolicLink(at: link, withDestinationURL: nested)
        do {
            try TestWorkspace.chooseFolders(ssd: link, work: customWork)
            fatalError("Geneste bestemming via een alias toegestaan")
        } catch {}
        try TestWorkspace.chooseFolders(ssd: customSSD, work: customWork)
        try TestWorkspace.prepare()
        let custom = try WorkflowStore.config()
        precondition(custom.phase == .local && custom.workLimit == 600_000_000_000)
        worker = WorkflowWorker()
        worker.step()
        precondition(WorkflowStore.queued().isEmpty && WorkflowStore.state().pendingBytes == sample.count)
        try TestWorkspace.toggleDisk()
        try WorkflowStore.enqueue(.sync)
        worker.step()
        precondition(fm.fileExists(atPath: customSSD.path) && WorkflowStore.queued().count == 1)
        try TestWorkspace.toggleDisk()
        worker.step()
        let published = try Data(contentsOf: customSSD.appendingPathComponent("voorbeeld"))
        precondition(sample == published)
        var enabled = try WorkflowStore.config()
        enabled.archiveEnabled = true
        try WorkflowStore.save(enabled)
        try sample.write(to: nested.appendingPathComponent("briefing"))
        try WorkflowStore.enqueue(.archive, paths: ["nested"])
        worker.step()
        precondition(!fm.fileExists(atPath: nested.path) && fm.fileExists(atPath: customSSD.appendingPathComponent("archief/nested/briefing").path))
        try WorkflowStore.enqueue(.restore, paths: ["nested"])
        worker.step()
        precondition(fm.fileExists(atPath: nested.appendingPathComponent("briefing").path))
        // A second confirmation from a stale window must converge without blocking automatic sync.
        try WorkflowStore.enqueue(.restore, paths: ["nested"])
        worker.step()
        precondition(WorkflowStore.state().phase == "Gereed")
        for _ in 0..<2 {
            try WorkflowStore.enqueue(.archive, paths: ["nested"])
            worker.step()
            precondition(WorkflowStore.state().phase == "Gereed")
        }
        let activeIndex = try ProjectStore.read(ProjectIndex.self, from: ProjectIndex.cacheURL)!
        let mirror = try ProjectStore.read(ProjectIndex.self, from: WorkflowStore.diskIndex)!
        let stored = try ProjectStore.read(ProjectIndex.self, from: WorkflowStore.archiveIndex)!
        let library = ProjectLocations(work: activeIndex.root, disk: mirror.root, archive: stored.root)!
        precondition(library.total == 2 * sample.count && library.diskBytes == 2 * sample.count)
        precondition(library.work?.bytes == Int64(sample.count) && library.archive?.bytes == Int64(sample.count))
        precondition(library.children.filter { $0.name == "nested" }.count == 1)
        try TestWorkspace.reset()
        for folder in [customSSD, customWork] {
            let retained = try Data(contentsOf: folder.appendingPathComponent("voorbeeld"))
            precondition(retained == sample)
        }
        // Relative sibling symlink as used on Robbert's laptop.
        let workLink = root.deletingLastPathComponent().appendingPathComponent("data")
        try fm.createSymbolicLink(atPath: workLink.path, withDestinationPath: customSSD.lastPathComponent)
        try TestWorkspace.chooseFolders(ssd: customSSD, work: workLink)
        try TestWorkspace.prepare()
        let linked = try WorkflowStore.config()
        precondition(linked.phase == .ssd && linked.dataPath == workLink.path && linked.diskHint == customSSD.path)
        worker = WorkflowWorker()
        worker.step()
        let linkedIndex = try ProjectStore.read(ProjectIndex.self, from: ProjectIndex.cacheURL)
        precondition(linkedIndex?.sourcePath == workLink.path)
        let inside = customSSD.appendingPathComponent("recursive")
        try fm.createSymbolicLink(at: inside, withDestinationURL: customSSD)
        do {
            try TestWorkspace.chooseFolders(ssd: customSSD, work: inside)
            fatalError("Recursieve werkmapkoppeling toegestaan")
        } catch {}
        try fm.removeItem(at: inside)
        var migratable = linked
        migratable.archiveEnabled = true
        try WorkflowStore.save(migratable)
        try TestWorkspace.toggleDisk()
        try WorkflowStore.enqueue(.migrate)
        worker.step()
        precondition(WorkflowStore.queued().count == 1)
        try TestWorkspace.toggleDisk()
        worker.step()
        let migrated = try WorkflowStore.config()
        let id = try TestDirectoryID(workLink)
        precondition(migrated.phase == .local && migrated.testFolders?.workID == id && id != linked.testFolders?.diskID)
        let copy = try Data(contentsOf: workLink.appendingPathComponent("voorbeeld"))
        precondition(copy == sample)
        worker = WorkflowWorker()
        try Data("bijgewerkt".utf8).write(to: workLink.appendingPathComponent("voorbeeld"))
        try WorkflowStore.enqueue(.sync)
        worker.step()
        let changed = try Data(contentsOf: customSSD.appendingPathComponent("voorbeeld"))
        precondition(changed == Data("bijgewerkt".utf8))
        var schedule = try WorkflowStore.config()
        precondition(!schedule.shouldSync && schedule.workMinutes == 1 && schedule.archiveHours == 24)
        schedule.scanMinutes = 15
        schedule.archiveScanHours = 48
        schedule.syncAfterScan = true
        try WorkflowStore.save(schedule)
        let savedSchedule = try WorkflowStore.config()
        precondition(savedSchedule.workMinutes == 15 && savedSchedule.archiveHours == 48 && savedSchedule.shouldSync)
        let edit = workLink.appendingPathComponent("na-scan")
        let copyEdit = customSSD.appendingPathComponent("na-scan")
        try sample.write(to: edit)
        try WorkflowStore.enqueue(.scan)
        worker.step()
        precondition(WorkflowStore.queued().map(\.kind) == [.sync])
        let scanned = try ProjectStore.read(ProjectIndex.self, from: ProjectIndex.cacheURL)!.scannedAt
        // SSD target appeared after the scan. The prepared plan must not overwrite it.
        try Data("tussendoor".utf8).write(to: copyEdit)
        worker.step()
        let preserved = try Data(contentsOf: copyEdit)
        precondition(preserved == Data("tussendoor".utf8) && WorkflowStore.state().phase == "Fout")
        try WorkflowStore.enqueue(.scan)
        worker.step()
        let rescan = try ProjectStore.read(ProjectIndex.self, from: ProjectIndex.cacheURL)!.scannedAt
        worker.step()
        let synced = try Data(contentsOf: copyEdit)
        let localStamp = try ProjectStore.read(ProjectIndex.self, from: ProjectIndex.cacheURL)!.scannedAt
        precondition(synced == sample && rescan != scanned && localStamp == rescan)
        worker.step()
        let idleStamp = try ProjectStore.read(ProjectIndex.self, from: ProjectIndex.cacheURL)!.scannedAt
        precondition(idleStamp == rescan && WorkflowStore.state().pendingFiles == 0)
        var clock = Date()
        worker = WorkflowWorker(now: { clock })
        schedule.syncAfterScan = false
        try WorkflowStore.save(schedule)
        try Data("handmatig".utf8).write(to: edit)
        worker.step()
        precondition(WorkflowStore.queued().isEmpty && WorkflowStore.state().pendingBytes > 0)
        let scheduled = try ProjectStore.read(ProjectIndex.self, from: ProjectIndex.cacheURL)!.scannedAt
        clock.addTimeInterval(15 * 60 - 1)
        worker.step()
        let early = try ProjectStore.read(ProjectIndex.self, from: ProjectIndex.cacheURL)!.scannedAt
        precondition(early == scheduled)
        clock.addTimeInterval(1)
        worker.step()
        let due = try ProjectStore.read(ProjectIndex.self, from: ProjectIndex.cacheURL)!.scannedAt
        precondition(due > early && WorkflowStore.queued().isEmpty)
        print("Scaninterval bewaard, scan direct gevolgd door sync, tussentijdse SSD-wijziging beschermd en werkmap eenmaal gelezen.")
        print("Werkpad met relatieve SSD-koppeling: opslaan, heropenen, migreren en lokaal synchroniseren geslaagd.")
        print("Eigen testmappen: indexeren, handmatige sync, ontkoppelen en reset met behoud van bestanden geslaagd.")
        print("Offline archiveren en herstellen, herstart, lokale sync, weekmelding en testreset geslaagd.")
    }
}
