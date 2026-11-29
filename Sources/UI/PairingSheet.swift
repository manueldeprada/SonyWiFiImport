import SwiftUI

@MainActor
@Observable
final class PairingController {
    enum State: Equatable {
        case ready
        case waiting(String)
        case paired(String)
        case failed(String)
    }

    private(set) var state: State = .ready
    @ObservationIgnored private var pairing: SWIUSBPairing?

    /// `SWIUSBPairing` calls back on the main queue.
    func start(identity: InitiatorIdentity, onSuccess: @escaping @MainActor (String) -> Void) {
        let pairing = SWIUSBPairing()
        self.pairing = pairing
        state = .waiting("Starting…")
        AppLog.shared.info("Pairing started. Waiting for a Sony camera on USB.")
        pairing.start(withGUID: identity.guid, name: identity.name, timeout: 180, status: { [weak self] message in
            MainActor.assumeIsolated {
                guard let self, case .waiting = self.state else { return }
                self.state = .waiting(message)
            }
        }, completion: { [weak self] cameraName, error in
            MainActor.assumeIsolated {
                self?.finish(cameraName: cameraName, error: error, onSuccess: onSuccess)
            }
        })
    }

    private func finish(cameraName: String?, error: Error?, onSuccess: @MainActor (String) -> Void) {
        pairing = nil
        if let cameraName {
            state = .paired(cameraName)
            AppLog.shared.info("Paired with \(cameraName).")
            onSuccess(cameraName)
        } else if let error = error as NSError?, error.domain == SWIPairingErrorDomain, error.code == SWIPairingError.cancelled.rawValue {
            state = .ready
            AppLog.shared.info("Pairing cancelled.")
        } else {
            let message = error?.localizedDescription ?? "Pairing failed."
            state = .failed(message)
            AppLog.shared.error("Pairing failed: \(message)")
        }
    }

    func cancel() {
        pairing?.cancel()
    }
}

struct PairingSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var controller = PairingController()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Pair your camera")
                .font(.title2.weight(.semibold))
            Text("Sony cameras send to a computer only after its ID was written to them over USB. You do this once per camera.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 12) {
                Step(number: 1, text: "On the camera, open the Setup menu and set USB Connection to Mass Storage.")
                Step(number: 2, text: "Click Start, then connect the camera to this Mac with a USB cable and turn it on.")
                Step(number: 3, text: "In the menu bar, click the accessories icon (a plug), choose the camera, and select Use with Sony Wi-Fi Import. macOS gives an app access to a USB device only after you choose this.")
                Step(number: 4, text: "After pairing, unplug the camera. Connect it to the same Wi-Fi network as this Mac and choose Send to Computer.")
            }

            statusView
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)

            HStack {
                Spacer()
                buttons
            }
        }
        .padding(24)
        .frame(width: 460)
        .onDisappear { controller.cancel() }
    }

    @ViewBuilder private var statusView: some View {
        switch controller.state {
        case .ready:
            EmptyView()
        case .waiting(let message):
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(message).foregroundStyle(.secondary)
            }
        case .paired(let name):
            Label("Paired with \(name). You can unplug the camera.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed(let message):
            Label {
                Text(message).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        switch controller.state {
        case .ready, .failed:
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(controller.state == .ready ? "Start" : "Try again") {
                controller.start(identity: model.preferences.identity) { name in
                    model.preferences.recordPairing(cameraName: name)
                }
            }
            .keyboardShortcut(.defaultAction)
        case .waiting:
            Button("Cancel") { controller.cancel() }
                .keyboardShortcut(.cancelAction)
        case .paired:
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
    }
}

private struct Step: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(.tint))
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
