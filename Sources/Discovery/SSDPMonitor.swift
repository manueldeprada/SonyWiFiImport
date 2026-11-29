import Darwin
import Foundation
import Network

/// Listens for SSDP on UDP port 1900 and reports Sony cameras in Send to Computer.
///
/// Discovery is passive: the camera announces itself several times a second
/// while it waits for a computer, so nothing ever connects to a camera that did
/// not ask for it. One M-SEARCH at start (and after a network change) finds a
/// camera that was already waiting before the app launched.
final class SSDPMonitor: @unchecked Sendable {
    typealias AnnouncementHandler = @Sendable (CameraAnnouncement) -> Void
    typealias StatusHandler = @Sendable (String) -> Void

    private let queue = DispatchQueue(label: "SonyWiFiImport.SSDPMonitor")
    private let onAnnouncement: AnnouncementHandler
    private let onStatus: StatusHandler
    private var descriptor: Int32 = -1
    private var readSource: DispatchSourceRead?
    private var pathMonitor: NWPathMonitor?
    private var lastInterfaces: [String] = []
    private var isRunning = false

    init(onAnnouncement: @escaping AnnouncementHandler, onStatus: @escaping StatusHandler) {
        self.onAnnouncement = onAnnouncement
        self.onStatus = onStatus
    }

    func start() {
        queue.async { [self] in
            guard !isRunning else { return }
            isRunning = true
            openSocket()
            let monitor = NWPathMonitor()
            // Called on `queue`, which owns all monitor state.
            monitor.pathUpdateHandler = { [weak self] path in
                self?.networkChanged(path)
            }
            monitor.start(queue: queue)
            pathMonitor = monitor
        }
    }

    func stop() {
        queue.async { [self] in
            isRunning = false
            pathMonitor?.cancel()
            pathMonitor = nil
            closeSocket()
        }
    }

    /// Asks cameras that are already waiting to answer.
    func search() {
        queue.async { [self] in sendSearch() }
    }

    // MARK: Socket

    private func openSocket() {
        closeSocket()
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else {
            onStatus("Could not create the discovery socket: \(String(cString: strerror(errno)))")
            return
        }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = SSDP.port.bigEndian
        address.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            onStatus("Could not listen on UDP port 1900: \(String(cString: strerror(errno)))")
            Darwin.close(fd)
            return
        }

        let joined = Self.ipv4Interfaces().filter { joinGroup(fd, interfaceAddress: $0.address) }
        lastInterfaces = joined.map(\.name)
        if joined.isEmpty {
            // Fall back to the default interface.
            _ = joinGroup(fd, interfaceAddress: in_addr(s_addr: INADDR_ANY))
        }

        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.drain() }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        descriptor = fd
        readSource = source
        onStatus("Listening for cameras on \(lastInterfaces.isEmpty ? "the default network" : lastInterfaces.joined(separator: ", ")).")
        sendSearch()
    }

    private func closeSocket() {
        readSource?.cancel()
        readSource = nil
        descriptor = -1
    }

    private func joinGroup(_ fd: Int32, interfaceAddress: in_addr) -> Bool {
        var request = ip_mreq(imr_multiaddr: in_addr(s_addr: inet_addr(SSDP.multicastAddress)), imr_interface: interfaceAddress)
        return setsockopt(fd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &request, socklen_t(MemoryLayout<ip_mreq>.size)) == 0
    }

    private func drain() {
        var buffer = [UInt8](repeating: 0, count: 8192)
        while descriptor >= 0 {
            var source = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = withUnsafeMutablePointer(to: &source) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(descriptor, &buffer, buffer.count, 0, $0, &length)
                }
            }
            guard count > 0 else { return }
            var addressText = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            inet_ntop(AF_INET, &source.sin_addr, &addressText, socklen_t(addressText.count))
            let sender = String(decoding: addressText.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let text = String(decoding: buffer.prefix(count), as: UTF8.self)
            if let message = SSDPMessage(text), let announcement = CameraAnnouncement(message, from: sender) {
                onAnnouncement(announcement)
            }
        }
    }

    private func sendSearch() {
        guard descriptor >= 0 else { return }
        var destination = sockaddr_in()
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = SSDP.port.bigEndian
        destination.sin_addr = in_addr(s_addr: inet_addr(SSDP.multicastAddress))
        let message = Array(SSDPMessage.search(for: SSDP.sendToComputerType).utf8)
        _ = withUnsafePointer(to: &destination) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(descriptor, message, message.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    // MARK: Network changes

    private func networkChanged(_ path: NWPath) {
        guard isRunning else { return }
        let names = Self.ipv4Interfaces().map(\.name)
        guard path.status == .satisfied, names != lastInterfaces else { return }
        openSocket()
    }

    private struct Interface {
        var name: String
        var address: in_addr
    }

    /// Up, multicast-capable IPv4 interfaces other than loopback.
    private static func ipv4Interfaces() -> [Interface] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var result: [Interface] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, flags & IFF_MULTICAST != 0,
                  let address = entry.pointee.ifa_addr, address.pointee.sa_family == sa_family_t(AF_INET)
            else { continue }
            let ipv4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            result.append(Interface(name: String(cString: entry.pointee.ifa_name), address: ipv4))
        }
        return result.sorted { $0.name < $1.name }
    }
}
