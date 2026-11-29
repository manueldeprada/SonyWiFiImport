import AppKit
import SwiftUI

struct MenuBarMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Text(statusLine)
        if model.isImporting {
            Button("Cancel import") { model.cancelImport() }
        }
        Divider()
        Button("Open Sony Wi-Fi Import") { show { openWindow(id: SonyWiFiImportApp.mainWindowID) } }
        Button("Show import folder") {
            try? FileManager.default.createDirectory(at: model.preferences.destination, withIntermediateDirectories: true)
            NSWorkspace.shared.activateFileViewerSelecting([model.preferences.destination])
        }
        Button("Activity") { show { openWindow(id: SonyWiFiImportApp.activityWindowID) } }
        Button("Settings…") { show { openSettings() } }
            .keyboardShortcut(",")
        Divider()
        Button("Quit Sony Wi-Fi Import") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var statusLine: String {
        switch model.phase {
        case .waiting:
            model.preferences.isPaired ? "Waiting for Send to Computer" : "Camera not paired yet"
        case .importing(let progress):
            switch progress.stage {
            case .connecting: "Connecting to the camera…"
            case .reading: "Reading the camera…"
            case .downloading: "Importing \(min(progress.completedFiles + 1, max(progress.totalFiles, 1))) of \(progress.totalFiles)"
            }
        case .finished(let summary):
            summary.imported > 0 ? "Imported \(summary.countDescription)" : "Nothing new to import"
        case .failed:
            "Last import failed"
        }
    }

    private func show(_ action: () -> Void) {
        NSApp.setActivationPolicy(.regular)
        action()
        NSApp.activate()
    }
}
