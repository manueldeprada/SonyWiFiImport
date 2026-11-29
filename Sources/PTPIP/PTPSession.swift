import Foundation

/// The identity this Mac presents to the camera. The camera only accepts it
/// after the same GUID was written to it over USB (see `SWIUSBPairing`).
struct InitiatorIdentity: Sendable, Equatable {
    var guid: Data
    var name: String
}

/// One PTP session with a camera over PTP/IP: a command connection and an
/// event connection, then OpenSession. All calls block, so run them off the
/// main thread. `cancel()` may be called from any thread.
final class PTPSession: @unchecked Sendable {
    static let port: UInt16 = 15740

    struct Timeouts: Sendable {
        var connect: TimeInterval = 8
        var handshake: TimeInterval = 15
        var operation: TimeInterval = 30
    }

    let cameraName: String
    let cameraGUID: Data
    private(set) var deviceInfo: PTPDeviceInfo?

    private let command: PTPIPSocket
    private let event: PTPIPSocket
    private let timeouts: Timeouts
    private let cancelLock = NSLock()
    private var cancelled = false
    private var nextTransactionID: UInt32 = 1
    private var usesSonyTransferMode = false

    private init(command: PTPIPSocket, event: PTPIPSocket, ack: InitCommandAck, timeouts: Timeouts) {
        self.command = command
        self.event = event
        self.cameraName = ack.responderName
        self.cameraGUID = ack.responderGUID
        self.timeouts = timeouts
    }

    /// Connects, performs the PTP/IP handshake, opens a PTP session and
    /// prepares a Sony camera for reading its files.
    static func open(host: String, identity: InitiatorIdentity, timeouts: Timeouts = Timeouts()) throws -> PTPSession {
        let command = try PTPIPSocket.connect(host: host, port: port, timeout: timeouts.connect)
        do {
            command.setReceiveTimeout(timeouts.handshake)
            try command.send(PTPIPRequest.initCommand(guid: identity.guid, name: identity.name))
            let reply = try command.receive(while: "accepting this Mac")
            let ack: InitCommandAck
            switch reply.type {
            case .initCommandAck:
                ack = try InitCommandAck(payload: reply.payload)
            case .initFail:
                throw PTPIPError.rejected(try InitFail(payload: reply.payload).explanation)
            default:
                throw PTPIPError.protocolViolation("packet type \(reply.type.rawValue) instead of InitCommandAck")
            }

            let event = try PTPIPSocket.connect(host: host, port: port, timeout: timeouts.connect)
            do {
                event.setReceiveTimeout(timeouts.handshake)
                try event.send(PTPIPRequest.initEvent(connectionNumber: ack.connectionNumber))
                let eventReply = try event.receive(while: "opening the event channel")
                switch eventReply.type {
                case .initEventAck:
                    break
                case .initFail:
                    throw PTPIPError.rejected(try InitFail(payload: eventReply.payload).explanation)
                default:
                    throw PTPIPError.protocolViolation("packet type \(eventReply.type.rawValue) instead of InitEventAck")
                }
            } catch {
                event.close(reset: true)
                throw error
            }

            command.setReceiveTimeout(timeouts.operation)
            let session = PTPSession(command: command, event: event, ack: ack, timeouts: timeouts)
            // OpenSession carries transaction ID 0; session ID 1.
            try session.transact(.openSession, transactionID: 0, parameters: [1]).requireOK(.openSession)
            try session.prepare()
            return session
        } catch {
            command.close(reset: true)
            throw error
        }
    }

    /// Reads DeviceInfo and, on Sony cameras that list operations 0x9280 and
    /// 0x9281, sends the start of Sony's transfer sequence. libgphoto2 does the
    /// same ("Some Sony cameras expect this before filesystem reading is available").
    private func prepare() throws {
        var data = Data()
        try transact(.getDeviceInfo, onData: { data.append($0) }).requireOK(.getDeviceInfo)
        let info = try PTPDeviceInfo(payload: data)
        deviceInfo = info
        usesSonyTransferMode = info.supportsSonyTransferMode
        if usesSonyTransferMode {
            try sonyTransferMode(SonyTransferMode.start)
        }
    }

    func objectHandles() throws -> [UInt32] {
        var data = Data()
        let response = try transact(.getObjectHandles, parameters: [0xFFFF_FFFF, 0, 0], onData: { data.append($0) })
        try response.requireOK(.getObjectHandles)
        return try Self.parseUInt32Array(data)
    }

    func objectInfo(handle: UInt32) throws -> PTPObjectInfo {
        var data = Data()
        let response = try transact(.getObjectInfo, parameters: [handle], onData: { data.append($0) })
        try response.requireOK(.getObjectInfo)
        return try PTPObjectInfo(handle: handle, payload: data)
    }

    /// Streams an object to `sink` without holding it in memory.
    /// `progress` receives the bytes received so far and the total from StartData.
    @discardableResult
    func downloadObject(handle: UInt32, sink: (Data) throws -> Void, progress: (UInt64, UInt64) -> Void) throws -> UInt64 {
        var total: UInt64 = 0
        var received: UInt64 = 0
        let response = try transact(.getObject, parameters: [handle], onStart: { total = $0; progress(0, $0) }, onData: { chunk in
            try sink(chunk)
            received += UInt64(chunk.count)
            progress(received, total)
        })
        try response.requireOK(.getObject)
        if total > 0, received != total {
            throw PTPIPError.protocolViolation("received \(received) of \(total) bytes")
        }
        return received
    }

    /// Ends the session so the camera knows the transfer is over: Sony's end
    /// sequence (libgphoto2: "Sony cameras expect to be issued this shutdown
    /// command after any operation in PTPIP mode"), CloseSession, then both
    /// connections close.
    func close() {
        if !isCancelled {
            command.setReceiveTimeout(5)
            if usesSonyTransferMode {
                try? sonyTransferMode(SonyTransferMode.end)
            }
            _ = try? transact(.closeSession)
        }
        command.close(reset: isCancelled)
        event.close(reset: isCancelled)
    }

    /// Aborts a blocking call on another thread and resets both connections.
    func cancel() {
        cancelLock.lock()
        cancelled = true
        cancelLock.unlock()
        command.interrupt()
        event.interrupt()
    }

    private var isCancelled: Bool {
        cancelLock.lock()
        defer { cancelLock.unlock() }
        return cancelled
    }

    // MARK: Sony transfer mode

    /// Operation 0x9280 with parameter 4 and a small data-out block, followed
    /// by 0x9281 with parameter 4, which returns data that is not used.
    private func sonyTransferMode(_ block: Data) throws {
        try transact(.sonyTransferMode, parameters: [4], dataOut: block).requireOK(.sonyTransferMode)
        try transact(.sonyTransferStatus, parameters: [4]).requireOK(.sonyTransferStatus)
    }

    // MARK: Transactions

    @discardableResult
    private func transact(
        _ operation: PTPOperation,
        transactionID explicitID: UInt32? = nil,
        parameters: [UInt32] = [],
        dataOut: Data? = nil,
        onStart: (UInt64) -> Void = { _ in },
        onData: (Data) throws -> Void = { _ in }
    ) throws -> OperationResponse {
        let transactionID = explicitID ?? takeTransactionID()
        do {
            try command.send(PTPIPRequest.operation(operation, transactionID: transactionID, parameters: parameters, sendsData: dataOut != nil))
            if let dataOut {
                try command.send(PTPIPRequest.startData(transactionID: transactionID, length: UInt64(dataOut.count)))
                try command.send(PTPIPRequest.endData(transactionID: transactionID, bytes: dataOut))
            }
            while true {
                let packet = try command.receive(while: "answering \(operation.name)")
                switch packet.type {
                case .startData:
                    let start = try StartData(payload: packet.payload)
                    try Self.check(start.transactionID, transactionID, operation)
                    onStart(start.totalLength)
                case .data, .endData:
                    let chunk = try DataChunk(payload: packet.payload)
                    try Self.check(chunk.transactionID, transactionID, operation)
                    if !chunk.bytes.isEmpty {
                        try onData(chunk.bytes)
                    }
                case .operationResponse:
                    let response = try OperationResponse(payload: packet.payload)
                    try Self.check(response.transactionID, transactionID, operation)
                    return response
                case .probeRequest:
                    try command.send(PTPIPRequest.probeResponse)
                case .event:
                    continue
                default:
                    throw PTPIPError.protocolViolation("packet type \(packet.type.rawValue) during \(operation.name)")
                }
            }
        } catch {
            throw isCancelled ? PTPIPError.cancelled : error
        }
    }

    private func takeTransactionID() -> UInt32 {
        defer { nextTransactionID &+= 1 }
        return nextTransactionID
    }

    private static func check(_ received: UInt32, _ expected: UInt32, _ operation: PTPOperation) throws {
        guard received == expected else {
            throw PTPIPError.protocolViolation("transaction \(received) instead of \(expected) in \(operation.name)")
        }
    }

    static func parseUInt32Array(_ data: Data) throws -> [UInt32] {
        var reader = ByteReader(data)
        let count = Int(try reader.u32())
        guard count <= reader.remaining / 4 else {
            throw PTPIPError.protocolViolation("array of \(count) values in \(data.count) bytes")
        }
        return try (0..<count).map { _ in try reader.u32() }
    }
}

private extension OperationResponse {
    func requireOK(_ operation: PTPOperation) throws {
        guard code == PTPResponseCode.ok else {
            throw PTPIPError.operationFailed(operation.name, code)
        }
    }
}
