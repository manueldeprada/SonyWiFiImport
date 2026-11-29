import AppKit
import SwiftUI

@main
struct SonyWiFiImportApp: App {
    static let mainWindowID = "main"
    static let activityWindowID = "activity"

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel.shared

    var body: some Scene {
        Window("Sony Wi-Fi Import", id: Self.mainWindowID) {
            MainView()
                .environment(model)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .appSettings) {
                Button("Pair camera…") { model.isPairingSheetPresented = true }
                    .disabled(model.isImporting)
            }
        }

        Window("Activity", id: Self.activityWindowID) {
            ActivityLogView()
        }
        .defaultSize(width: 640, height: 380)

        MenuBarExtra {
            MenuBarMenu()
                .environment(model)
        } label: {
            Image(systemName: model.menuBarSymbol)
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var launchedAsLoginItem = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // One instance only: two would compete for the camera.
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0 != NSRunningApplication.current }
        if let other = others.first {
            other.activate()
            NSApp.terminate(nil)
            return
        }
        let event = NSAppleEventManager.shared().currentAppleEvent
        launchedAsLoginItem = event?.eventID == kAEOpenApplication
            && event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Show the Dock icon while a window is open; hide it when the last one
        // closes and the app keeps running in the menu bar.
        let center = NotificationCenter.default
        center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                if window?.styleMask.contains(.titled) == true {
                    _ = NSApp.setActivationPolicy(.regular)
                }
            }
        }
        center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let hasWindow = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) }
                    if !hasWindow, AppModel.shared.preferences.keepRunningInMenuBar {
                        NSApp.setActivationPolicy(.accessory)
                    }
                }
            }
        }

        MainActor.assumeIsolated {
            AppModel.shared.start()
            if launchedAsLoginItem, AppModel.shared.preferences.keepRunningInMenuBar {
                NSApp.setActivationPolicy(.accessory)
                for window in NSApp.windows where window.identifier?.rawValue.hasPrefix(SonyWiFiImportApp.mainWindowID) == true {
                    window.close()
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated { !AppModel.shared.preferences.keepRunningInMenuBar }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            guard AppModel.shared.isImporting else { return .terminateNow }
            let alert = NSAlert()
            alert.messageText = "An import is in progress"
            alert.informativeText = "Quitting stops the import. Files that finished downloading are kept."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Keep importing")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
            AppModel.shared.cancelImport()
            return .terminateNow
        }
    }
}

extension AppModel {
    var menuBarSymbol: String {
        switch phase {
        case .waiting: "camera"
        case .importing: "arrow.down.circle"
        case .finished: "checkmark.circle"
        case .failed: "exclamationmark.triangle"
        }
    }
}
