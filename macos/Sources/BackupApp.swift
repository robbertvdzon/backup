import AppKit
import ServiceManagement
import SwiftUI

struct BackupApp: App {
    @NSApplicationDelegateAdaptor(BackupAppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("Werkmap-back-up", id: "backup") {
            SelectionApp()
        }
        .defaultSize(width: 1140, height: 720)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

@MainActor
final class BackupAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--agent") {
            NSApp.terminate(nil)
            return
        }
        if let iconURL = Bundle.main.url(forResource: "WerkmapBackup", withExtension: "icns"),
           let icon = NSImage(contentsOf: iconURL) {
            NSApp.applicationIconImage = icon
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@MainActor
final class LegacyAgent: ObservableObject {
    @Published var warning: String?
    @Published var checked = false

    func stop() {
        // Older builds registered a writer. Retire it before presenting the selection-only release.
        let service = SMAppService.agent(plistName: "nl.robbertvdzon.werkmapbackup.agent.plist")
        if service.status == .enabled || service.status == .requiresApproval {
            do {
                try service.unregister()
            } catch {
                warning = "Het oude achtergrondproces kon niet worden afgemeld: \(error.localizedDescription)"
            }
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["print", "gui/\(getuid())/nl.robbertvdzon.werkmapbackup.agent"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus == 0 {
                let stop = Process()
                stop.executableURL = URL(fileURLWithPath: "/bin/launchctl")
                stop.arguments = ["bootout", "gui/\(getuid())/nl.robbertvdzon.werkmapbackup.agent"]
                stop.standardOutput = FileHandle.nullDevice
                stop.standardError = FileHandle.nullDevice
                try stop.run()
                stop.waitUntilExit()
                if stop.terminationStatus != 0 {
                    warning = "Het oude achtergrondproces draait nog. Sluit het via Systeeminstellingen."
                }
            }
        } catch {
            warning = "De status van het oude achtergrondproces kon niet worden gecontroleerd."
        }
        checked = true
    }
}

struct SelectionApp: View {
    @StateObject private var legacy = LegacyAgent()
    @State private var page = CommandLine.arguments.contains("--show-workflow") ? "workflow" : "selection"

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 18) {
                Text("Werkmap-back-up").font(.headline)
                Picker("Scherm", selection: $page) {
                    Text("Overzicht").tag("overview")
                    Text("Archiefselectie").tag("selection")
                    Text("Archief beheren").tag("workflow")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 400)
                Spacer()

            }
            .padding(.horizontal, 24).padding(.vertical, 12)
            Divider()
            if let warning = legacy.warning {
                Text(warning).font(.callout).foregroundStyle(.orange).padding(12)
            }
            if legacy.checked {
                if page == "workflow" { WorkflowView() }
                else { ProjectPlanner(showOverview: page == "overview") }
            } else {
                ProgressView("Selectieversie voorbereiden…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 980, minHeight: 540)
        .task {
            legacy.stop()
            // Older saved window frames can predate the file inspector.
            if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "backup" }) {
                window.contentMinSize = NSSize(width: 980, height: 540)
                let current = window.contentLayoutRect.size
                if current.width < 980 || current.height < 540 {
                    window.setContentSize(NSSize(width: max(980, current.width), height: max(540, current.height)))
                }
            }
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("nl.robbertvdzon.werkmapbackup.showWorkflow"))) { _ in
            page = "workflow"
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
