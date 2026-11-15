import AppKit

@main
enum BackupEntryPoint {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst() == ["--agent"] {
            BackupAgent().listen()
        } else {
            BackupApp.main()
        }
    }
}

@MainActor
final class BackupAgent: NSObject {
    private let workspace = NSWorkspace.shared
    private let queue = DispatchQueue(label: "nl.robbertvdzon.werkmapbackup.copy", qos: .utility)
    private var nextCheck = Date.distantPast
    private var running = false
    private var mountedVolume: URL?
    private var workFolder: URL?

    func listen() {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: AgentState.directory, withIntermediateDirectories: true)
        } catch {
            NSLog("WerkmapBackup: %@", error.localizedDescription)
            return
        }
        let lockURL = AgentState.directory.appendingPathComponent("agent.lock")
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return }

        workspace.notificationCenter.addObserver(self, selector: #selector(volumeMounted(_:)),
                                                  name: NSWorkspace.didMountNotification, object: nil)
        workspace.notificationCenter.addObserver(self, selector: #selector(woke(_:)),
                                                  name: NSWorkspace.didWakeNotification, object: nil)
        let timer = Timer(timeInterval: 2, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        defer { timer.invalidate(); workspace.notificationCenter.removeObserver(self) }
        var initial = AgentState.read()
        initial.phase = .waiting
        initial.detail = nil
        initial.updated = Date()
        try? initial.write()
        tick()
        RunLoop.main.run()
    }

    @objc private func volumeMounted(_ event: Notification) {
        guard let mounted = event.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL,
              let selected = selectedLocations.volume,
              mounted.standardizedFileURL.path == selected.standardizedFileURL.path else { return }
        nextCheck = .distantPast
        showDashboard()
        tick()
    }

    @objc private func woke(_ notification: Notification) {
        tick()
    }

    private var selectedLocations: BackupLocations {
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        let defaults = UserDefaults.standard
        return .resolve(workPath: defaults.string(forKey: "workPath") ?? BackupLocations.defaultWorkPath,
                        volumeID: defaults.string(forKey: "volumeID") ?? "",
                        volumeName: defaults.string(forKey: "volumeName") ?? "data")
    }

    @objc private func tick() {
        guard !running else { return }
        let locations = selectedLocations
        if locations.volume != mountedVolume || locations.workFolder != workFolder {
            mountedVolume = locations.volume
            workFolder = locations.workFolder
            nextCheck = .distantPast
        }
        guard let volume = locations.volume,
              let identifier = UserDefaults.standard.string(forKey: "volumeID"),
              !identifier.isEmpty else { return }
        let manual = (try? FileManager.default.removeItem(at: AgentState.requestURL)) != nil
        guard manual || Date() >= nextCheck else { return }
        nextCheck = Date().addingTimeInterval(3600)
        running = true
        queue.async {
            Self.backUp(locations, volume: volume, identifier: identifier)
            DispatchQueue.main.async { self.running = false }
        }
    }

    private nonisolated static func backUp(_ locations: BackupLocations, volume: URL, identifier: String) {
        var state = AgentState.read()
        if state.source != locations.workFolder.path || state.volumeID != identifier {
            state = AgentState()
            state.source = locations.workFolder.path
            state.volumeID = identifier
        }
        func update(_ phase: AgentState.Phase, detail: String? = nil) throws {
            state.phase = phase
            state.detail = detail
            state.updated = Date()
            try state.write()
        }

        do {
            let date = try BackupEngine().run(source: locations.workFolder, destination: locations.backupFolder,
                                              volumeID: identifier) {
                let probe = URL(fileURLWithPath: volume.path)
                let values = try probe.resourceValues(forKeys: [.volumeUUIDStringKey, .isVolumeKey])
                guard values.isVolume == true, values.volumeUUIDString == identifier else {
                    throw BackupFailure("De geselecteerde SSD is niet meer aangekoppeld.")
                }
            } report: { phase in
                try update(phase)
            }
            if let date {
                state.lastSuccess = date
                try update(.done)
            } else if state.lastSuccess == nil {
                state.lastSuccess = Date()
                try update(.done)
            } else {
                try update(.unchanged)
            }
        } catch {
            try? update(.failed, detail: error.localizedDescription)
        }
    }

    private func showDashboard() {
        let options = NSWorkspace.OpenConfiguration()
        options.activates = true
        workspace.openApplication(at: Bundle.main.bundleURL, configuration: options)
    }
}
