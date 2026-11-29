import Foundation

/// An SSDP datagram (UPnP Device Architecture 1.0, section 1).
struct SSDPMessage: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        case notify
        case searchResponse
        case search
        case other
    }

    var kind: Kind
    /// Header names in lowercase.
    var headers: [String: String]

    init?(_ text: String) {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        guard let startLine = lines.first?.uppercased() else { return nil }
        if startLine.hasPrefix("NOTIFY ") {
            kind = .notify
        } else if startLine.hasPrefix("HTTP/1.1 200") || startLine.hasPrefix("HTTP/1.0 200") {
            kind = .searchResponse
        } else if startLine.hasPrefix("M-SEARCH ") {
            kind = .search
        } else {
            kind = .other
        }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        self.headers = headers
    }

    /// NT for NOTIFY, ST for search responses.
    var notificationType: String? { headers["nt"] ?? headers["st"] }

    static func search(for target: String) -> String {
        [
            "M-SEARCH * HTTP/1.1",
            "HOST: \(SSDP.multicastAddress):\(SSDP.port)",
            "MAN: \"ssdp:discover\"",
            "MX: 2",
            "ST: \(target)",
            "", "",
        ].joined(separator: "\r\n")
    }
}

enum SSDP {
    static let multicastAddress = "239.255.255.250"
    static let port: UInt16 = 1900
    /// What a Sony camera announces while Send to Computer is waiting for a computer.
    static let sendToComputerType = "urn:microsoft-com:device:mtp:1"
}

/// A Sony camera announcing (or ending) Send to Computer.
struct CameraAnnouncement: Sendable, Equatable {
    /// The UUID from the USN header. Stable for a camera, so it identifies the camera across networks.
    var cameraID: String
    var address: String
    var isLeaving: Bool

    /// Recognizes the camera's announcement. A capture of an a6400 in Send to Computer shows:
    ///
    ///     NT: urn:microsoft-com:device:mtp:1
    ///     USN: uuid:00000000-0001-0010-8000-d44da4bd1dc3::urn:microsoft-com:device:mtp:1
    ///     X-AV-Server-Info: av=5.0; hn=""; cn="Sony Corporation"; mn="SonyImagingDevice"; mv="1.0";
    init?(_ message: SSDPMessage, from address: String) {
        guard message.kind == .notify || message.kind == .searchResponse,
              message.notificationType?.lowercased() == SSDP.sendToComputerType,
              let usn = message.headers["usn"],
              let cameraID = Self.uuid(fromUSN: usn)
        else { return nil }
        let vendorText = [message.headers["x-av-server-info"], message.headers["server"]]
            .compactMap { $0 }
            .joined(separator: " ")
            .lowercased()
        guard vendorText.contains("sony") else { return nil }
        self.cameraID = cameraID
        self.address = address
        self.isLeaving = message.headers["nts"]?.lowercased() == "ssdp:byebye"
    }

    static func uuid(fromUSN usn: String) -> String? {
        guard usn.lowercased().hasPrefix("uuid:") else { return nil }
        let value = usn.dropFirst(5)
        let uuid = value.range(of: "::").map { value[..<$0.lowerBound] } ?? value
        return uuid.isEmpty ? nil : uuid.lowercased()
    }
}
