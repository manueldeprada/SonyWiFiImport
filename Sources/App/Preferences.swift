import Foundation
import Observation

/// A camera this Mac imported from, identified by the UUID it announces on the network.
struct KnownCamera: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var lastAddress: String
    var lastImport: Date?
    var lastImportCount: Int = 0
}

/// A successful USB pairing. The network UUID is unknown until the first import.
struct PairingRecord: Codable, Equatable, Sendable {
    var cameraName: String
    var date: Date
}

/// All persistent settings. Stored in the app's user defaults.
@MainActor
@Observable
final class Preferences {
    private enum Key {
        static let destination = "destinationPath"
        static let layout = "folderLayout"
        static let skipPreviouslyImported = "skipPreviouslyImported"
        static let keepRunningInMenuBar = "keepRunningInMenuBar"
        static let notifyWhenDone = "notifyWhenDone"
        static let cameras = "knownCameras"
        static let pairing = "lastPairing"
        static let identityGUID = "identityGUID"
        static let identityName = "identityName"
    }

    @ObservationIgnored private let defaults: UserDefaults

    var destination: URL { didSet { defaults.set(destination.path, forKey: Key.destination) } }
    var layout: FolderLayout { didSet { defaults.set(layout.rawValue, forKey: Key.layout) } }
    var skipPreviouslyImported: Bool { didSet { defaults.set(skipPreviouslyImported, forKey: Key.skipPreviouslyImported) } }
    var keepRunningInMenuBar: Bool { didSet { defaults.set(keepRunningInMenuBar, forKey: Key.keepRunningInMenuBar) } }
    var notifyWhenDone: Bool { didSet { defaults.set(notifyWhenDone, forKey: Key.notifyWhenDone) } }
    private(set) var cameras: [KnownCamera] { didSet { store(cameras, forKey: Key.cameras) } }
    private(set) var pairing: PairingRecord? { didSet { store(pairing, forKey: Key.pairing) } }
    private(set) var identity: InitiatorIdentity

    static var defaultDestination: URL {
        FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sony Wi-Fi Import", isDirectory: true)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        destination = defaults.string(forKey: Key.destination).map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Self.defaultDestination
        layout = defaults.string(forKey: Key.layout).flatMap(FolderLayout.init(rawValue:)) ?? .byDate
        skipPreviouslyImported = defaults.object(forKey: Key.skipPreviouslyImported) as? Bool ?? true
        keepRunningInMenuBar = defaults.object(forKey: Key.keepRunningInMenuBar) as? Bool ?? true
        notifyWhenDone = defaults.object(forKey: Key.notifyWhenDone) as? Bool ?? true
        cameras = Self.load([KnownCamera].self, from: defaults, key: Key.cameras) ?? []
        pairing = Self.load(PairingRecord.self, from: defaults, key: Key.pairing)
        identity = Self.loadOrCreateIdentity(defaults)
    }

    var isPaired: Bool { pairing != nil || !cameras.isEmpty }

    func recordPairing(cameraName: String) {
        pairing = PairingRecord(cameraName: cameraName, date: Date())
    }

    func recordImport(cameraID: String, name: String, address: String, count: Int, date: Date) {
        if let index = cameras.firstIndex(where: { $0.id == cameraID }) {
            cameras[index].name = name
            cameras[index].lastAddress = address
            cameras[index].lastImport = date
            cameras[index].lastImportCount = count
        } else {
            cameras.append(KnownCamera(id: cameraID, name: name, lastAddress: address, lastImport: date, lastImportCount: count))
        }
    }

    func forgetCamera(_ id: String) {
        cameras.removeAll { $0.id == id }
    }

    /// Restores defaults. Keeping the identity keeps the camera's pairing valid;
    /// discarding it means the camera must be paired again over USB.
    func reset(keepIdentity: Bool) {
        let identity = self.identity
        let pairing = self.pairing
        if let domain = Bundle.main.bundleIdentifier {
            defaults.removePersistentDomain(forName: domain)
        }
        if keepIdentity {
            defaults.set(identity.guid.hexString, forKey: Key.identityGUID)
            defaults.set(identity.name, forKey: Key.identityName)
        }
        destination = Self.defaultDestination
        layout = .byDate
        skipPreviouslyImported = true
        keepRunningInMenuBar = true
        notifyWhenDone = true
        cameras = []
        self.pairing = keepIdentity ? pairing : nil
        self.identity = Self.loadOrCreateIdentity(defaults)
    }

    // MARK: Identity

    /// Each Mac gets its own GUID, so a camera paired with this Mac does not
    /// accept another computer running this app. Each 8-byte half starts with
    /// FF FF, like the GUIDs Sony's own software writes.
    private static func loadOrCreateIdentity(_ defaults: UserDefaults) -> InitiatorIdentity {
        if let hex = defaults.string(forKey: Key.identityGUID), let guid = Data(hexString: hex), guid.count == 16,
           let name = defaults.string(forKey: Key.identityName), !name.isEmpty {
            return InitiatorIdentity(guid: guid, name: name)
        }
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        bytes[0] = 0xFF; bytes[1] = 0xFF; bytes[8] = 0xFF; bytes[9] = 0xFF
        let identity = InitiatorIdentity(guid: Data(bytes), name: cameraFacingName())
        defaults.set(identity.guid.hexString, forKey: Key.identityGUID)
        defaults.set(identity.name, forKey: Key.identityName)
        return identity
    }

    /// The camera stores at most 7 ASCII characters for the computer's name.
    private static func cameraFacingName() -> String {
        let computer = Host.current().localizedName ?? "Mac"
        let ascii = computer.unicodeScalars.filter { $0.isASCII && (CharacterSet.alphanumerics.contains($0)) }
        let name = String(String.UnicodeScalarView(ascii.prefix(7)))
        return name.isEmpty ? "Mac" : name
    }

    // MARK: Coding

    private func store<T: Encodable>(_ value: T?, forKey key: String) {
        if let value, let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private static func load<T: Decodable>(_ type: T.Type, from defaults: UserDefaults, key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}
