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
        precondition(start.bytes > AppFiles.workLimit)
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
        print("Offline archiveren en herstellen, herstart, lokale sync, weekmelding en testreset geslaagd.")
    }
}
