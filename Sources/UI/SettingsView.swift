import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var isConfirmingReset = false

    var body: some View {
        @Bindable var preferences = model.preferences
        Form {
            Section("General") {
                Toggle("Open at login", isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                ))
                Toggle(isOn: $preferences.keepRunningInMenuBar) {
                    Text("Keep running in the menu bar")
                    Text("Closing the window leaves the app listening for your camera. Quit from the menu bar icon.")
                }
                Toggle("Notify me when an import finishes", isOn: $preferences.notifyWhenDone)
            }

            Section("Pairing") {
                LabeledContent("Name shown to the camera", value: preferences.identity.name)
                LabeledContent("Pairing ID") {
                    Text(preferences.identity.guid.hexString.chunked(by: 4).joined(separator: " "))
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                }
                Text("The camera only accepts this Mac after this ID was written to it over USB. Each Mac has its own ID.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Reset") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reset Sony Wi-Fi Import")
                        Text("Restores default settings and forgets cameras and the import history. Imported files are not touched.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Reset…", role: .destructive) { isConfirmingReset = true }
                        .disabled(model.isImporting)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .alert("Reset Sony Wi-Fi Import?", isPresented: $isConfirmingReset) {
            Button("Reset and keep pairing") { model.resetEverything(keepPairing: true) }
            Button("Reset everything", role: .destructive) { model.resetEverything(keepPairing: false) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This restores default settings and forgets known cameras and which files were imported. Keep pairing so the camera still recognizes this Mac, or reset everything to create a new pairing ID; the camera then has to be paired again over USB.")
        }
    }
}

private extension String {
    func chunked(by size: Int) -> [String] {
        stride(from: 0, to: count, by: size).map { offset in
            let start = index(startIndex, offsetBy: offset)
            let end = index(start, offsetBy: size, limitedBy: endIndex) ?? endIndex
            return String(self[start..<end])
        }
    }
}
