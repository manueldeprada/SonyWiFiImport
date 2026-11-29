import Darwin
import Foundation

/// A blocking TCP connection to the camera's PTP/IP port.
///
/// Sony cameras serve one PTP/IP client at a time and keep a half-closed
/// connection around for tens of seconds. So a connection that is abandoned
/// is reset (SO_LINGER 0) rather than closed gracefully, which frees the
/// camera's slot at once.
final class PTPIPSocket: @unchecked Sendable {
    /// Upper bound for one packet, to reject garbage lengths before allocating.
    static let maximumPacketSize = 64 * 1024 * 1024

    private let lock = NSLock()
    private var fileDescriptor: Int32
    private var isClosed = false

    private init(fileDescriptor: Int32) {
        self.fileDescriptor = fileDescriptor
    }

    deinit {
        close(reset: true)
    }

    static func connect(host: String, port: UInt16, timeout: TimeInterval) throws -> PTPIPSocket {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else {
            throw PTPIPError.connectFailed("\(host) is not an IPv4 address")
        }

        let descriptor = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard descriptor >= 0 else {
            throw PTPIPError.connectFailed(String(cString: strerror(errno)))
        }
        let socket = PTPIPSocket(fileDescriptor: descriptor)
        var one: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(descriptor, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_KEEPALIVE, &one, socklen_t(MemoryLayout<Int32>.size))

        // Connect without blocking, then wait for the result with a deadline.
        let flags = fcntl(descriptor, F_GETFL)
        _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result != 0 {
            guard errno == EINPROGRESS else {
                throw PTPIPError.connectFailed(String(cString: strerror(errno)))
            }
            var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&pollDescriptor, 1, Int32(timeout * 1000))
            if ready == 0 {
                throw PTPIPError.connectFailed("no answer within \(Int(timeout)) seconds")
            }
            var socketError: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &socketError, &length)
            if ready < 0 || socketError != 0 {
                throw PTPIPError.connectFailed(String(cString: strerror(socketError != 0 ? socketError : errno)))
            }
        }
        _ = fcntl(descriptor, F_SETFL, flags & ~O_NONBLOCK)
        return socket
    }

    /// The longest time a single receive may wait for the camera.
    func setReceiveTimeout(_ timeout: TimeInterval) {
        var value = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(fileDescriptor, SOL_SOCKET, SO_RCVTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fileDescriptor, SOL_SOCKET, SO_SNDTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
    }

    func send(_ packet: PTPIPPacket) throws {
        let data = packet.encoded()
        try data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var sent = 0
            while sent < buffer.count {
                let result = Darwin.send(fileDescriptor, base.advanced(by: sent), buffer.count - sent, 0)
                if result < 0 {
                    if errno == EINTR { continue }
                    throw errorForFailedIO(step: "sending a request")
                }
                sent += result
            }
        }
    }

    /// Reads one complete packet. `step` describes what the app was waiting for, for error messages.
    func receive(while step: String) throws -> PTPIPPacket {
        let header = try readExactly(PTPIPPacket.headerSize, step: step)
        let (type, length) = try PTPIPPacket.parseHeader(header)
        guard length <= Self.maximumPacketSize else {
            throw PTPIPError.protocolViolation("packet of \(length) bytes")
        }
        return PTPIPPacket(type: type, payload: try readExactly(length, step: step))
    }

    /// Closes the socket. `reset` sends a TCP reset instead of a graceful close.
    func close(reset: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return }
        isClosed = true
        if reset {
            var linger = Darwin.linger(l_onoff: 1, l_linger: 0)
            setsockopt(fileDescriptor, SOL_SOCKET, SO_LINGER, &linger, socklen_t(MemoryLayout<Darwin.linger>.size))
        }
        Darwin.close(fileDescriptor)
    }

    /// Wakes up a thread blocked in `receive` or `send`; safe to call from any thread.
    func interrupt() {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return }
        shutdown(fileDescriptor, SHUT_RDWR)
    }

    private func readExactly(_ count: Int, step: String) throws -> Data {
        var data = Data(count: count)
        guard count > 0 else { return data }
        try data.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var received = 0
            while received < count {
                let result = recv(fileDescriptor, base.advanced(by: received), count - received, 0)
                if result == 0 {
                    throw PTPIPError.closedByCamera
                }
                if result < 0 {
                    if errno == EINTR { continue }
                    throw errorForFailedIO(step: step)
                }
                received += result
            }
        }
        return data
    }

    private func errorForFailedIO(step: String) -> PTPIPError {
        switch errno {
        case EAGAIN:
            return .timedOut(step)
        case ECONNRESET, EPIPE, ENOTCONN:
            return .closedByCamera
        default:
            return .connectFailed(String(cString: strerror(errno)))
        }
    }
}
