import AppKit
import UserNotifications
import ServiceManagement
import SwiftUI

struct BackupApp: App {
    @NSApplicationDelegateAdaptor(BackupAppDelegate.self) private var appDelegate

    var body: some Scene {
        Window(AppFiles.testing ? "Archief · Testomgeving" : "Archief", id: "backup") {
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
final class BackupAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound] }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--agent") {
            NSApp.terminate(nil)
            return
        }
        UNUserNotificationCenter.current().delegate = self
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
    @State private var ready = false
    @State private var issue: String?
    @State private var generation = UUID()

    var body: some View {
        VStack(spacing: 0) {
            if let warning = legacy.warning ?? issue { Text(warning).padding().foregroundStyle(.orange) }
            if ready {
                WorkflowView {
                    ready = false
                    Task {
                        do { try await TestRunner.shared.reset(); generation = UUID() }
                        catch { issue = error.localizedDescription }
                        ready = true
                    }
                }
                .id(generation)
            } else if issue == nil {
                ProgressView("Mappen voorbereiden…")
            }
        }
        .frame(minWidth: 940, maxWidth: .infinity, minHeight: 550, maxHeight: .infinity)
        .task {
            do {
                if AppFiles.testing { try TestRunner.shared.start() } else { legacy.stop() }
                ready = true
            } catch { issue = error.localizedDescription }
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: Notification.Name("nl.robbertvdzon.werkmapbackup.showWorkflow"))) { _ in
            if !AppFiles.testing { NSApp.activate(ignoringOtherApps: true) }
        }
    }
}
