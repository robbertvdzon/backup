import Foundation

struct WorkflowConfig: Codable, Equatable {
    enum Phase: String, Codable { case ssd, local }
    var phase: Phase = .ssd
    var archiveEnabled = false
    var volumeID = ""
    var diskHint = ""
    var dataPath = AppFiles.source
    var aliasPath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("externeSSD").path
    var testFolders: TestFolderPair?
    var scanMinutes: Int?
    var archiveScanHours: Int?
    var syncAfterScan: Bool?
    static let scanIntervals = [1, 5, 15, 30, 60]
    static let archiveIntervals = [6, 12, 24, 48]
    var workMinutes: Int { scanMinutes.flatMap { Self.scanIntervals.contains($0) ? $0 : nil } ?? 1 }
    var archiveHours: Int { archiveScanHours.flatMap { Self.archiveIntervals.contains($0) ? $0 : nil } ?? 24 }
    var shouldSync: Bool { syncAfterScan ?? testFolders?.automaticSync ?? true }
    var revision = UUID()
    var usesExampleFiles: Bool { AppFiles.testing && testFolders == nil }
    var workLimit: Int64 { usesExampleFiles ? 600_000 : 600_000_000_000 }
    var limitText: String { usesExampleFiles ? "600 kB" : "600 GB" }

    static let url = AppFiles.directory.appendingPathComponent("workflow.json")
    var isConfigured: Bool { !volumeID.isEmpty && !diskHint.isEmpty }
}

struct WorkflowState: Codable {
    var phase = "Wacht"
    var detail = ""
    var pendingBytes: Int64 = 0
    var pendingFiles = 0
    var doneFiles = 0
    var totalFiles = 0
    var lastCompletion: String?
    var completedAt: Date?
    var lastSuccess: Date?
    var monitoringSince: Date?
    var lastReminder: Date?
    var monitoredVolume: String?
    var monitoredDataPath: String?

    func reminderDue(at now: Date) -> Bool {
        guard let baseline = lastSuccess ?? monitoringSince,
              now.timeIntervalSince(baseline) >= 7 * 86400 else { return false }
        return lastReminder.map { now.timeIntervalSince($0) >= 86400 } ?? true
    }
    var lastSeenDisk: Date?
    var heartbeat = Date()
    var busy = false

    static let url = AppFiles.directory.appendingPathComponent("workflow-status.json")
}

struct WorkflowCommand: Codable, Identifiable {
    enum Kind: String, Codable { case sync, archive, restore, migrate, scan }
    let id: UUID
    let created: Date
    let kind: Kind
    let paths: [String]
    let revision: UUID
    let volumeID: String
    let dataPath: String

    var completion: String {
        let subject = paths.count == 1 ? (paths[0] as NSString).lastPathComponent : "\(paths.count) mappen"
        switch kind {
        case .archive: return subject + " gearchiveerd"
        case .restore: return subject + " teruggezet"
        case .migrate: return "Overgang naar lokaal werken voltooid"
        case .scan: return "Mappenlijst vernieuwd"
        case .sync: return "Werkmap gesynchroniseerd"
        }
    }

    static let directory = AppFiles.directory.appendingPathComponent("requests")
}

struct WorkflowSession: Codable, Identifiable {
    let id: UUID
    let started: Date
    var finished: Date?
    let action: String
    var result: String
    var log: [String]

    static let directory = AppFiles.directory.appendingPathComponent("sessions")
}

struct WorkflowError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

enum WorkflowStore {
    static let activeIndex = AppFiles.directory.appendingPathComponent("workflow-active-index.json")
    static let diskIndex = AppFiles.directory.appendingPathComponent("workflow-disk-index.json")
    static let archiveIndex = AppFiles.directory.appendingPathComponent("workflow-archive-index.json")

    static func config() throws -> WorkflowConfig {
        try ProjectStore.read(WorkflowConfig.self, from: WorkflowConfig.url) ?? WorkflowConfig()
    }

    static func state() -> WorkflowState {
        (try? ProjectStore.read(WorkflowState.self, from: WorkflowState.url)) ?? WorkflowState()
    }

    static func save(_ config: WorkflowConfig) throws {
        try locked {
            var changed = config
            changed.revision = UUID()
            try ProjectStore.write(changed, to: WorkflowConfig.url)
        }
    }

    @discardableResult static func enqueue(_ kind: WorkflowCommand.Kind, paths: [String] = []) throws -> UUID {
        let config = try self.config()
        guard config.isConfigured else { throw WorkflowError("Kies eerst de SSD in Instellingen.") }
        let command = WorkflowCommand(id: UUID(), created: Date(), kind: kind,
                                      paths: paths, revision: config.revision,
                                      volumeID: config.volumeID, dataPath: config.dataPath)
        try ProjectStore.write(command, to: WorkflowCommand.directory
            .appendingPathComponent(command.created.timeIntervalSince1970.description + "-" + command.id.uuidString + ".json"))
        return command.id
    }

    static func locked<Result>(_ action: () throws -> Result) throws -> Result {
        try FileManager.default.createDirectory(at: AppFiles.directory, withIntermediateDirectories: true)
        let descriptor = open(AppFiles.directory.appendingPathComponent("workflow.lock").path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw WorkflowError("Kan het procesbestand niet openen.") }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw WorkflowError("Er loopt een bewerking. Wacht tot die is afgerond.")
        }
        defer { flock(descriptor, LOCK_UN) }
        return try action()
    }

    static func queued(in directory: URL = WorkflowCommand.directory) -> [WorkflowCommand] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }.compactMap {
            try? ProjectStore.read(WorkflowCommand.self, from: $0)
        }
    }

    static func disk(for config: WorkflowConfig) -> URL? {
        guard config.isConfigured else { return nil }
        if AppFiles.testing {
            return (try? TestWorkspace.validate(config)) == nil ? nil : URL(fileURLWithPath: config.diskHint, isDirectory: true)
        }
        return FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeUUIDStringKey])?
            .first { url in
                (try? url.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString == config.volumeID
            }
    }

    static func verify(_ root: URL, config: WorkflowConfig) throws {
        if AppFiles.testing {
            guard root.standardizedFileURL.path == URL(fileURLWithPath: config.diskHint).standardizedFileURL.path else {
                throw WorkflowError("Onbekende testschijf.")
            }
            try TestWorkspace.validate(config)
            return
        }
        let values = try URL(fileURLWithPath: root.path).resourceValues(forKeys: [.volumeUUIDStringKey, .isVolumeKey])
        guard values.isVolume == true, values.volumeUUIDString == config.volumeID else {
            throw WorkflowError("De ingestelde SSD is niet beschikbaar.")
        }
    }

    static func sessions() -> [WorkflowSession] {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: WorkflowSession.directory, includingPropertiesForKeys: nil)) ?? []
        return urls.sorted { $0.lastPathComponent > $1.lastPathComponent }.prefix(30).compactMap {
            try? ProjectStore.read(WorkflowSession.self, from: $0)
        }
    }
}
