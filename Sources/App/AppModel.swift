import AppKit
import Foundation
import Observation
import ServiceManagement
import UserNotifications

/// What the app is doing. The camera starts every import with Send to
/// Computer; the app never connects to a camera that did not ask for it.
enum ImportPhase: Equatable {
    case waiting
    case importing(ImportProgress)
    case finished(ImportSummary)
    case failed(ImportFailure)
}

struct ImportFailure: Equatable {
    enum Remedy: Equatable {
        case pairAgain
        case restartSendToComputer
        case checkNetwork
        case chooseFolder
        case none
    }

    var cameraName: String?
    var message: String
    var remedy: Remedy
    var date = Date()
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    /// After a session, announcements from that camera are ignored until it
    /// has been silent this long (it left Send to Computer).
    static let quietPeriod: TimeInterval = 15
    /// The camera announces itself a moment before its PTP/IP server accepts
    /// connections, so the first connection waits this long.
    static let warmUpDelay: Duration = .seconds(2)

    let preferences = Preferences()
    @ObservationIgnored let ledger = ImportLedger()

    private(set) var phase: ImportPhase = .waiting
    private(set) var discoveryStatus = "Starting…"
    private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    var isPairingSheetPresented = false

    @ObservationIgnored private var monitor: SSDPMonitor?
    @ObservationIgnored private var engine: ImportEngine?
    @ObservationIgnored private var lastSeen: [String: Date] = [:]
    /// Cameras whose announcements are ignored: the one being imported, and
    /// any that finished a session and still announce.
    @ObservationIgnored private var gated: Set<String> = []
    @ObservationIgnored private var importingCameraID: String?
    @ObservationIgnored private var scheduled: Set<String> = []
    @ObservationIgnored private var addresses: [String: String] = [:]
    @ObservationIgnored private var gateTimer: Timer?

    private init() {}

    func start() {
        guard monitor == nil else { return }
        let monitor = SSDPMonitor(
            onAnnouncement: { announcement in
                Task { @MainActor in AppModel.shared.handle(announcement) }
            },
            onStatus: { status in
                AppLog.shared.info(status)
                Task { @MainActor in AppModel.shared.discoveryStatus = status }
            }
        )
        self.monitor = monitor
        monitor.start()
        gateTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            Task { @MainActor in AppModel.shared.releaseQuietCameras() }
        }
        AppLog.shared.info("Sony Wi-Fi Import \(Bundle.main.shortVersion) started. Import folder: \(preferences.destination.path).")
    }

    var isImporting: Bool {
        if case .importing = phase { return true }
        return false
    }

    // MARK: Discovery

    private func handle(_ announcement: CameraAnnouncement) {
        let id = announcement.cameraID
        if announcement.isLeaving {
            lastSeen[id] = nil
            gated.remove(id)
            return
        }
        let firstSighting = lastSeen[id].map { Date().timeIntervalSince($0) > Self.quietPeriod } ?? true
        lastSeen[id] = Date()
        addresses[id] = announcement.address
        if firstSighting {
            AppLog.shared.info("Camera \(id) at \(announcement.address) is in Send to Computer.")
        }
        guard !gated.contains(id), !scheduled.contains(id), engine == nil else { return }
        scheduled.insert(id)
        Task {
            try? await Task.sleep(for: Self.warmUpDelay)
            scheduled.remove(id)
            // The camera may have left Send to Computer in the meantime.
            guard !gated.contains(id), engine == nil, lastSeen[id] != nil, let address = addresses[id] else { return }
            startImport(cameraID: id, address: address)
        }
    }

    /// A camera that stopped announcing left Send to Computer; its next
    /// announcement is a new request. A camera being imported is never released:
    /// it stops announcing during the session.
    private func releaseQuietCameras() {
        let now = Date()
        for id in gated where id != importingCameraID && now.timeIntervalSince(lastSeen[id] ?? .distantPast) > Self.quietPeriod {
            gated.remove(id)
        }
    }

    // MARK: Import

    private func startImport(cameraID: String, address: String) {
        let destination = preferences.destination
        if destination == Preferences.defaultDestination {
            try? FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        }
        let settings = ImportSettings(
            destination: destination,
            layout: preferences.layout,
            skipPreviouslyImported: preferences.skipPreviouslyImported
        )
        let identity = preferences.identity
        let ledger = ledger
        let engine = ImportEngine()
        self.engine = engine
        importingCameraID = cameraID
        gated.insert(cameraID)
        phase = .importing(ImportProgress(stage: .connecting(attempt: 1)))
        AppLog.shared.info("Starting import from \(address).")

        Task.detached(priority: .userInitiated) {
            let result = Result {
                try engine.run(address: address, cameraID: cameraID, identity: identity, settings: settings, ledger: ledger) { progress in
                    Task { @MainActor in AppModel.shared.update(progress, engine: engine) }
                }
            }
            await MainActor.run {
                AppModel.shared.finish(result, cameraID: cameraID, address: address, engine: engine)
            }
        }
    }

    private func update(_ progress: ImportProgress, engine: ImportEngine) {
        guard self.engine === engine, case .importing = phase else { return }
        phase = .importing(progress)
    }

    private func finish(_ result: Result<ImportSummary, Error>, cameraID: String, address: String, engine: ImportEngine) {
        guard self.engine === engine else { return }
        self.engine = nil
        importingCameraID = nil
        // The camera may keep announcing after the session; that is not a new request.
        gated.insert(cameraID)
        lastSeen[cameraID] = Date()
        switch result {
        case .success(let summary):
            phase = .finished(summary)
            preferences.recordImport(cameraID: cameraID, name: summary.cameraName, address: address,
                                     count: summary.imported, date: summary.finishedAt)
            AppLog.shared.info("Imported \(summary.photos) photos and \(summary.videos) videos from \(summary.cameraName); \(summary.alreadyImported) were already imported.")
            notify(summary)
        case .failure(let error as PTPIPError) where error == .cancelled:
            phase = .waiting
            AppLog.shared.info("Import cancelled.")
        case .failure(let error):
            let failure = Self.failure(for: error, cameraName: preferences.cameras.first { $0.id == cameraID }?.name)
            phase = .failed(failure)
            AppLog.shared.error("Import failed: \(error.localizedDescription)")
        }
    }

    func cancelImport() {
        engine?.cancel()
    }

    /// Back to waiting. If a camera is still announcing, the next announcement starts an import.
    func dismissResult() {
        phase = .waiting
    }

    func tryAgain() {
        gated.removeAll()
        phase = .waiting
        monitor?.search()
    }

    private static func failure(for error: Error, cameraName: String?) -> ImportFailure {
        let message = error.localizedDescription
        switch error {
        case PTPIPError.rejected:
            return ImportFailure(cameraName: cameraName, message: message, remedy: .pairAgain)
        case PTPIPError.timedOut("accepting this Mac"):
            return ImportFailure(cameraName: cameraName, message: message, remedy: .restartSendToComputer)
        case is PTPIPError:
            return ImportFailure(cameraName: cameraName, message: message, remedy: .checkNetwork)
        case ImportError.destinationUnavailable:
            return ImportFailure(cameraName: cameraName, message: message, remedy: .chooseFolder)
        default:
            return ImportFailure(cameraName: cameraName, message: message, remedy: .none)
        }
    }

    // MARK: Cameras and reset

    func forgetCamera(_ camera: KnownCamera) {
        ledger.forget(camera: camera.id)
        preferences.forgetCamera(camera.id)
        AppLog.shared.info("Forgot \(camera.name) and its import history.")
    }

    func importedCount(for camera: KnownCamera) -> Int {
        ledger.count(camera: camera.id)
    }

    func resetEverything(keepPairing: Bool) {
        cancelImport()
        if launchAtLogin { setLaunchAtLogin(false) }
        preferences.reset(keepIdentity: keepPairing)
        ledger.forgetAll()
        ActivityLog.shared.clear()
        gated.removeAll()
        lastSeen.removeAll()
        phase = .waiting
        AppLog.shared.info(keepPairing
            ? "Reset settings, cameras and import history. The pairing ID was kept."
            : "Reset settings, cameras, import history and the pairing ID. Pair the camera again before importing.")
    }

    // MARK: Login item

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            AppLog.shared.error("Could not change the login item: \(error.localizedDescription)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Notifications

    private func notify(_ summary: ImportSummary) {
        guard preferences.notifyWhenDone, !NSApp.isActive else { return }
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        content.title = summary.imported > 0 ? "Imported \(summary.countDescription)" : "Nothing new to import"
        content.body = "From \(summary.cameraName) to \(preferences.destination.lastPathComponent)."
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        Task {
            guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            try? await center.add(request)
        }
    }
}

extension ImportSummary {
    var countDescription: String {
        var parts: [String] = []
        if photos > 0 { parts.append(photos == 1 ? "1 photo" : "\(photos) photos") }
        if videos > 0 { parts.append(videos == 1 ? "1 video" : "\(videos) videos") }
        return parts.isEmpty ? "no new files" : parts.joined(separator: " and ")
    }
}

extension Bundle {
    var shortVersion: String {
        object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }
}
