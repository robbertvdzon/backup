import AppKit
import ServiceManagement
import SwiftUI

struct BackupApp: App {
    @NSApplicationDelegateAdaptor(BackupAppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Werkmap-back-up", id: "backup") {
            Dashboard(appDelegate: appDelegate)
        }
        .defaultSize(width: 620, height: 430)
        .windowResizability(.contentMinSize)

        Window("Archiefplanning", id: "projects") {
            ProjectPlanner()
        }
        .defaultSize(width: 900, height: 640)
        .windowResizability(.contentMinSize)
    }
}

@MainActor
final class BackupAppDelegate: NSObject, NSApplicationDelegate {
    var showDashboard: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let iconURL = Bundle.main.url(forResource: "WerkmapBackup", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(volumeMounted(_:)),
            name: NSWorkspace.didMountNotification, object: nil
        )
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    @objc private func volumeMounted(_ event: Notification) {
        let defaults = UserDefaults.standard
        let locations = BackupLocations.resolve(
            workPath: defaults.string(forKey: "workPath") ?? BackupLocations.defaultWorkPath,
            volumeID: defaults.string(forKey: "volumeID") ?? "",
            volumeName: defaults.string(forKey: "volumeName") ?? "data"
        )
        guard let mounted = event.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL,
              locations.volume?.standardizedFileURL.path == mounted.standardizedFileURL.path
        else { return }
        showDashboard?()
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct Dashboard: View {
    let appDelegate: BackupAppDelegate
    @Environment(\.openWindow) private var openWindow

    @AppStorage("workPath") private var workPath = BackupLocations.defaultWorkPath
    @AppStorage("volumeID") private var volumeID = ""
    @AppStorage("volumeName") private var volumeName = "data"

    @State private var status: BackupStatus?
    @State private var workFolderSize: WorkFolderSize?
    @State private var refreshID = UUID()
    @State private var notice: String?
    @State private var agentState = AgentState()
    @State private var agentStatus = SMAppService.Status.notRegistered

    private var service: SMAppService {
        .agent(plistName: "nl.robbertvdzon.werkmapbackup.agent.plist")
    }

    private var selectedState: AgentState {
        guard agentState.source == workPath, agentState.volumeID == volumeID else { return AgentState() }
        return agentState
    }

    private var locations: BackupLocations {
        .resolve(workPath: workPath, volumeID: volumeID, volumeName: volumeName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Werkmap").font(.title2.bold())
                Spacer()
                Button("Archiefplanning…") { openWindow(id: "projects") }
                Button(action: requestRefresh) {
                    Label("Vernieuwen", systemImage: "arrow.clockwise")
                }
            }

            folderRow("Lokale werkmap", icon: "folder", status: status?.workFolder,
                      detail: workFolderDetail, isBackup: false)
            folderRow("Externe back-up", icon: "externaldrive",
                      status: status?.externalBackup,
                      detail: "\(locations.backupFolder.path)\nLaatste geslaagde back-up: \(lastSuccess)",
                      isBackup: true)
            backupControls

            HStack(spacing: 8) {
                statusRow("Backblaze", icon: "cloud", state: "Status onbekend", color: .secondary,
                          detail: nil, isDemo: true)
                statusRow("Syncthing · Robberts MacBook", icon: "arrow.triangle.2.circlepath",
                          state: "Status onbekend", color: .secondary, detail: nil, isDemo: true)
            }

            Spacer(minLength: 0)
            Divider()
            HStack {
                Button("Kies werkmap…") { chooseWorkFolder() }.disabled(isBusy)
                Button("Kies externe schijf…") { chooseVolume() }.disabled(isBusy)
            }
            if let notice {
                Text(notice).font(.footnote).foregroundStyle(.orange)
                    .lineLimit(2).help(notice)
            }
            Text(buildDescription)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .padding(16)
        .frame(minWidth: 590)
        .onAppear {
            let openDashboard = openWindow
            appDelegate.showDashboard = { openDashboard(id: "backup") }
        }
        .task(id: refreshID) { await refresh() }
        .task {
            while !Task.isCancelled {
                let current = AgentState.read()
                if current != agentState {
                    if current.phase == .done { requestRefresh() }
                    agentState = current
                }
                agentStatus = service.status
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            requestRefresh()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            requestRefresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            requestRefresh()
        }
    }

    private var buildDescription: String {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "onbekend"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "onbekend"
        let timestamp = bundle.object(forInfoDictionaryKey: "BuildTimestamp") as? String
        let date = timestamp.flatMap { ISO8601DateFormatter().date(from: $0) }
        let builtAt = date?.formatted(date: .abbreviated, time: .standard) ?? "onbekend"
        return "Versie \(version) (build \(build)) · Gebouwd \(builtAt)"
    }

    private var lastSuccess: String {
        selectedState.lastSuccess?.formatted(date: .abbreviated, time: .shortened) ?? "onbekend"
    }

    private var agentMessage: String {
        switch selectedState.phase {
        case .waiting: locations.volume == nil ? "Wacht op de externe SSD" : "Wacht op de volgende controle"
        case .checking: "Controleren op wijzigingen…"
        case .copying: "Bezig met back-up…"
        case .verifying: "Kopie controleren…"
        case .done: "SSD-back-up voltooid"
        case .unchanged: "Geen wijzigingen sinds de laatste back-up"
        case .failed: selectedState.detail ?? "SSD-back-up mislukt"
        }
    }

    private var isBusy: Bool {
        agentStatus == .enabled && [.checking, .copying, .verifying].contains(selectedState.phase)
    }

    @ViewBuilder private var backupControls: some View {
        if agentStatus == .enabled {
            HStack {
                if isBusy { ProgressView().controlSize(.small) }
                Text(agentMessage).lineLimit(2).help(agentMessage)
                    .foregroundStyle(selectedState.phase == .failed ? Color.orange : Color.secondary)
                Spacer()
                Button("Start back-up") { requestBackup() }
                    .disabled(isBusy || locations.volume == nil || volumeID.isEmpty)
            }
        } else if agentStatus == .requiresApproval {
            Button("Keur achtergrondproces goed in Systeeminstellingen") {
                SMAppService.openSystemSettingsLoginItems()
            }
        } else {
            HStack {
                Button("Activeer SSD-back-up") { enableBackup() }
                    .disabled(volumeID.isEmpty || locations.volume == nil)
                if volumeID.isEmpty {
                    Text("Kies eerst de externe schijf.").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func enableBackup() {
        do {
            try service.register()
            notice = nil
        } catch {
            notice = error.localizedDescription
        }
        agentStatus = service.status
    }

    private func requestBackup() {
        do {
            try FileManager.default.createDirectory(at: AgentState.directory, withIntermediateDirectories: true)
            try Data().write(to: AgentState.requestURL, options: .atomic)
            notice = nil
        } catch {
            notice = error.localizedDescription
        }
    }

    private var workFolderDetail: String {
        let size: String
        switch workFolderSize {
        case .bytes(let bytes): size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        case .unavailable: size = "Grootte onbekend"
        case nil: size = "Grootte berekenen…"
        }
        return "\(locations.workFolder.path)\n\(size)"
    }

    private func folderRow(_ title: String, icon: String, status: FolderStatus?,
                           detail: String, isBackup: Bool) -> some View {
        let label: String
        let color: Color
        switch status {
        case .none: (label, color) = ("Bezig met controleren", .secondary)
        case .unavailable: (label, color) = ("Schijf niet beschikbaar", .orange)
        case .missing: (label, color) = (isBackup ? "Back-upmap ontbreekt" : "Map ontbreekt", .orange)
        case .notDirectory: (label, color) = ("Locatie is geen map", .orange)
        case .unreadable: (label, color) = ("Geen toegang tot de map", .orange)
        case .empty: (label, color) = ("Map is leeg", .orange)
        case .present:
            (label, color) = (isBackup ? "Back-upmap bevat bestanden · volledigheid niet gecontroleerd" :
                              "Werkmap bevat bestanden", .blue)
        }
        return statusRow(title, icon: icon, state: label, color: color, detail: detail)
    }

    private func statusRow(_ title: String, icon: String, state: String, color: Color,
                           detail: String?, isDemo: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).font(.system(size: 19)).frame(width: 20)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(state).foregroundStyle(color)
                if let detail {
                    Text(detail).font(.footnote.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle).help(detail)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            if isDemo {
                Text("Demo").font(.caption.weight(.medium))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.quaternary, in: Capsule())
                    .help("Voorbeeldstatus. Er is geen verbinding met deze dienst.")
            }
        }
        .padding(8)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }

    private func requestRefresh() {
        refreshID = UUID()
    }

    private func refresh() async {
        let current = locations
        let request = refreshID
        workFolderSize = nil
        let check = Task.detached(priority: .utility) {
            BackupStatus.inspect(workFolder: current.workFolder, volume: current.volume,
                                 backupFolder: current.backupFolder)
        }
        let folderStatus = await check.value
        guard !Task.isCancelled, request == refreshID else { return }
        status = folderStatus
        guard folderStatus.workFolder == .present || folderStatus.workFolder == .empty else {
            workFolderSize = .unavailable
            return
        }

        let scan = Task.detached(priority: .utility) {
            WorkFolderSize.measure(current.workFolder)
        }
        let size = await withTaskCancellationHandler {
            await scan.value
        } onCancel: {
            scan.cancel()
        }
        guard !Task.isCancelled, request == refreshID else { return }
        workFolderSize = size
    }

    private func chooseWorkFolder() {
        guard let folder = chooseDirectory(title: "Kies de actieve werkmap", startingAt: locations.workFolder) else {
            return
        }
        workPath = folder.path
        notice = nil
        requestRefresh()
    }

    private func chooseVolume() {
        guard let folder = chooseDirectory(title: "Kies het externe volume", startingAt: locations.volume) else {
            return
        }
        guard let values = try? folder.resourceValues(forKeys: [.volumeURLKey, .volumeUUIDStringKey]),
              let volume = values.volume, volume.deletingLastPathComponent().path == "/Volumes",
              let identifier = values.volumeUUIDString else {
            notice = "Kies een externe schijf met een volume-ID."
            return
        }
        volumeName = volume.lastPathComponent
        volumeID = identifier
        notice = nil
        requestRefresh()
    }

    private func chooseDirectory(title: String, startingAt: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = startingAt
        return panel.runModal() == .OK ? panel.url : nil
    }

}
