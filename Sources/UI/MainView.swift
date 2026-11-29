import AppKit
import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            StatusPanel()
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
            Divider()
            Form {
                CameraSection()
                ImportSection()
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            HStack {
                Spacer()
                Button("Activity") { openWindow(id: SonyWiFiImportApp.activityWindowID) }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .frame(width: 540)
        .frame(minHeight: 600)
        .sheet(isPresented: $model.isPairingSheetPresented) {
            PairingSheet()
        }
    }
}

// MARK: Status

private struct StatusPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            symbol
                .font(.system(size: 30, weight: .regular))
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 6) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 96, alignment: .top)
    }

    @ViewBuilder private var symbol: some View {
        switch model.phase {
        case .waiting:
            Image(systemName: model.preferences.isPaired ? "camera" : "cable.connector")
                .foregroundStyle(.secondary)
        case .importing:
            Image(systemName: "arrow.down.circle")
                .foregroundStyle(.tint)
                .symbolEffect(.pulse)
        case .finished:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .waiting:
            if model.preferences.isPaired {
                Text("Ready to import").font(.title3.weight(.semibold))
                Text("On the camera, choose Send to Computer in the Network menu. Photos and videos are saved to \(model.preferences.destination.displayPath).")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(model.discoveryStatus)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                Text("Pair your camera once").font(.title3.weight(.semibold))
                Text("The camera only sends to computers it knows. Pairing writes this Mac's ID to the camera over a USB cable and takes about a minute.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Pair camera…") { model.isPairingSheetPresented = true }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
            }

        case .importing(let progress):
            ImportingStatus(progress: progress)

        case .finished(let summary):
            Text(summary.imported > 0 ? "Imported \(summary.countDescription)" : "Nothing new to import")
                .font(.title3.weight(.semibold))
            Text(finishedDetail(summary))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if !summary.newFiles.isEmpty {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(summary.newFiles) }
                }
                Button("Done") { model.dismissResult() }
            }
            .padding(.top, 4)

        case .failed(let failure):
            Text("Import failed").font(.title3.weight(.semibold))
            Text(failure.message)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let hint = failure.remedy.hint {
                Text(hint)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                switch failure.remedy {
                case .pairAgain:
                    Button("Pair camera…") { model.isPairingSheetPresented = true }
                        .buttonStyle(.borderedProminent)
                case .chooseFolder:
                    Button("Choose folder…") { FolderPicker.choose(for: model.preferences) }
                        .buttonStyle(.borderedProminent)
                case .restartSendToComputer, .checkNetwork, .none:
                    EmptyView()
                }
                Button("Try again") { model.tryAgain() }
                Button("Dismiss") { model.dismissResult() }
            }
            .padding(.top, 4)
        }
    }

    private func finishedDetail(_ summary: ImportSummary) -> String {
        var parts = ["From \(summary.cameraName) at \(summary.finishedAt.formatted(date: .omitted, time: .shortened))"]
        if summary.bytes > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(summary.bytes), countStyle: .file))
        }
        if summary.alreadyImported > 0 {
            parts.append("\(summary.alreadyImported) imported earlier")
        }
        return parts.joined(separator: " · ")
    }
}

private struct ImportingStatus: View {
    @Environment(AppModel.self) private var model
    let progress: ImportProgress

    var body: some View {
        switch progress.stage {
        case .connecting(let attempt):
            Text("Connecting to the camera…").font(.title3.weight(.semibold))
            Text(attempt > 1 ? "Attempt \(attempt) of \(ImportEngine.connectAttempts). The camera accepts one connection at a time." : "The camera asked to send its photos.")
                .foregroundStyle(.secondary)
            ProgressView().controlSize(.small)
            cancelButton
        case .reading(let found):
            Text("Reading \(progress.cameraName ?? "the camera")…").font(.title3.weight(.semibold))
            Text(found > 0 ? "Found \(found) photos and videos so far." : "Listing the photos and videos on the card.")
                .foregroundStyle(.secondary)
            ProgressView().controlSize(.small)
            cancelButton
        case .downloading:
            Text("Importing from \(progress.cameraName ?? "the camera")").font(.title3.weight(.semibold))
            if let fraction = progress.fraction {
                ProgressView(value: fraction)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            Text(downloadDetail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)
            cancelButton
        }
    }

    private var cancelButton: some View {
        Button("Cancel") { model.cancelImport() }
            .padding(.top, 2)
    }

    private var downloadDetail: String {
        guard progress.totalFiles > 0 else { return "Nothing new to download." }
        let index = min(progress.completedFiles + 1, progress.totalFiles)
        var text = "\(index) of \(progress.totalFiles)"
        if !progress.currentFile.isEmpty {
            text += " · \(progress.currentFile)"
        }
        if progress.currentFileTotal > 0 {
            let done = ByteCountFormatter.string(fromByteCount: Int64(progress.currentFileBytes), countStyle: .file)
            let total = ByteCountFormatter.string(fromByteCount: Int64(progress.currentFileTotal), countStyle: .file)
            text += " · \(done) of \(total)"
        }
        return text
    }
}

extension ImportFailure.Remedy {
    var hint: String? {
        switch self {
        case .pairAgain:
            "The camera does not know this Mac. Pair it again over USB."
        case .restartSendToComputer:
            "The camera accepted the connection but did not answer. This happens when it already sent its photos or is paired with another computer. End Send to Computer on the camera and choose it again."
        case .checkNetwork:
            "Check that the camera and this Mac are on the same Wi-Fi network, then choose Send to Computer on the camera again."
        case .chooseFolder:
            nil
        case .none:
            nil
        }
    }
}

// MARK: Camera

private struct CameraSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            if model.preferences.cameras.isEmpty {
                if let pairing = model.preferences.pairing {
                    LabeledContent(pairing.cameraName) {
                        Text("Paired \(pairing.date.formatted(date: .abbreviated, time: .omitted)) · no imports yet")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("No camera paired yet.")
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(model.preferences.cameras) { camera in
                    LabeledContent(camera.name) {
                        Text(lastImportText(camera))
                            .foregroundStyle(.secondary)
                    }
                    .contextMenu {
                        Button("Forget camera and import history", role: .destructive) { model.forgetCamera(camera) }
                    }
                }
            }
            HStack {
                Spacer()
                Button(model.preferences.isPaired ? "Pair again…" : "Pair camera…") {
                    model.isPairingSheetPresented = true
                }
                .disabled(model.isImporting)
            }
        } header: {
            Text("Camera")
        }
    }

    private func lastImportText(_ camera: KnownCamera) -> String {
        guard let date = camera.lastImport else { return "No imports yet" }
        let when = date.formatted(.relative(presentation: .named))
        let files = camera.lastImportCount == 1 ? "1 new file" : "\(camera.lastImportCount) new files"
        return "Last import \(when), \(files)"
    }
}

// MARK: Import settings

private struct ImportSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var preferences = model.preferences
        Section {
            LabeledContent("Save to") {
                HStack(spacing: 8) {
                    Text(preferences.destination.displayPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(preferences.destination.path)
                    Button("Change…") { FolderPicker.choose(for: preferences) }
                    Button {
                        try? FileManager.default.createDirectory(at: preferences.destination, withIntermediateDirectories: true)
                        NSWorkspace.shared.activateFileViewerSelecting([preferences.destination])
                    } label: {
                        Image(systemName: "folder")
                    }
                    .help("Show in Finder")
                }
            }
            Picker("Subfolders", selection: $preferences.layout) {
                ForEach(FolderLayout.allCases) { layout in
                    Text(layout.title).tag(layout)
                }
            }
            Toggle(isOn: $preferences.skipPreviouslyImported) {
                Text("Skip files imported before")
                Text("Files you moved or deleted after an import are not downloaded again.")
            }
        } header: {
            Text("Import")
        }
        .disabled(model.isImporting)
    }
}

enum FolderPicker {
    @MainActor
    static func choose(for preferences: Preferences) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose where imported photos and videos are saved."
        panel.directoryURL = preferences.destination
        if panel.runModal() == .OK, let url = panel.url {
            preferences.destination = url
            AppLog.shared.info("Import folder set to \(url.path).")
        }
    }
}

extension URL {
    /// The path with the home folder shown as ~.
    var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}
