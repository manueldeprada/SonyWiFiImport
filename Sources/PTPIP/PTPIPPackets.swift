import Foundation

/// Packet types from the PTP/IP specification (CIPA DC-005).
enum PTPIPPacketType: UInt32, Sendable {
    case initCommandRequest = 1
    case initCommandAck = 2
    case initEventRequest = 3
    case initEventAck = 4
    case initFail = 5
    case operationRequest = 6
    case operationResponse = 7
    case event = 8
    case startData = 9
    case data = 10
    case cancel = 11
    case endData = 12
    case probeRequest = 13
    case probeResponse = 14
}

/// A framed packet: a 32-bit length that includes the 8-byte header, a 32-bit type, then the payload.
struct PTPIPPacket: Sendable, Equatable {
    static let headerSize = 8

    var type: PTPIPPacketType
    var payload: Data

    func encoded() -> Data {
        var writer = ByteWriter()
        writer.u32(UInt32(Self.headerSize + payload.count))
        writer.u32(type.rawValue)
        writer.bytes(payload)
        return writer.data
    }

    /// Parses the 8-byte header and returns the packet type and payload length.
    static func parseHeader(_ header: Data) throws -> (type: PTPIPPacketType, payloadLength: Int) {
        var reader = ByteReader(header)
        let length = try reader.u32()
        let rawType = try reader.u32()
        guard length >= UInt32(headerSize) else {
            throw PTPIPError.protocolViolation("packet length \(length) is shorter than its header")
        }
        guard let type = PTPIPPacketType(rawValue: rawType) else {
            throw PTPIPError.protocolViolation("unknown packet type \(rawType)")
        }
        return (type, Int(length) - headerSize)
    }
}

/// PTP operation codes used by the importer.
enum PTPOperation: UInt16, Sendable {
    case getDeviceInfo = 0x1001
    case openSession = 0x1002
    case closeSession = 0x1003
    case getStorageIDs = 0x1004
    case getObjectHandles = 0x1007
    case getObjectInfo = 0x1008
    case getObject = 0x1009
    /// Sony vendor operations libgphoto2 sends around a PTP/IP transfer
    /// (ptp_sony_9280 / ptp_sony_9281). Their names are not public.
    case sonyTransferMode = 0x9280
    case sonyTransferStatus = 0x9281

    var name: String {
        switch self {
        case .getDeviceInfo: "GetDeviceInfo"
        case .openSession: "OpenSession"
        case .closeSession: "CloseSession"
        case .getStorageIDs: "GetStorageIDs"
        case .getObjectHandles: "GetObjectHandles"
        case .getObjectInfo: "GetObjectInfo"
        case .getObject: "GetObject"
        case .sonyTransferMode: "Sony operation 0x9280"
        case .sonyTransferStatus: "Sony operation 0x9281"
        }
    }
}

enum PTPResponseCode {
    static let ok: UInt16 = 0x2001

    static func name(_ code: UInt16) -> String {
        switch code {
        case 0x2001: "OK"
        case 0x2002: "general error"
        case 0x2003: "session not open"
        case 0x2005: "operation not supported"
        case 0x2009: "invalid object handle"
        case 0x200F: "access denied"
        case 0x2019: "device busy"
        case 0x201E: "session already open"
        default: String(format: "response 0x%04X", code)
        }
    }
}

/// Builders for the packets this app sends.
enum PTPIPRequest {
    /// The PTP/IP protocol version, 1.0.
    static let protocolVersion: UInt32 = 0x0001_0000

    static func initCommand(guid: Data, name: String) -> PTPIPPacket {
        var writer = ByteWriter()
        writer.bytes(guid)
        writer.nullTerminatedUTF16(name)
        writer.u32(protocolVersion)
        return PTPIPPacket(type: .initCommandRequest, payload: writer.data)
    }

    static func initEvent(connectionNumber: UInt32) -> PTPIPPacket {
        var writer = ByteWriter()
        writer.u32(connectionNumber)
        return PTPIPPacket(type: .initEventRequest, payload: writer.data)
    }

    /// Data phase 1 means "no data, or data from the camera"; 2 means the
    /// request is followed by StartData and EndData from this Mac.
    static func operation(_ operation: PTPOperation, transactionID: UInt32, parameters: [UInt32] = [], sendsData: Bool = false) -> PTPIPPacket {
        var writer = ByteWriter()
        writer.u32(sendsData ? 2 : 1)
        writer.u16(operation.rawValue)
        writer.u32(transactionID)
        for parameter in parameters {
            writer.u32(parameter)
        }
        return PTPIPPacket(type: .operationRequest, payload: writer.data)
    }

    static func startData(transactionID: UInt32, length: UInt64) -> PTPIPPacket {
        var writer = ByteWriter()
        writer.u32(transactionID)
        writer.u64(length)
        return PTPIPPacket(type: .startData, payload: writer.data)
    }

    static func endData(transactionID: UInt32, bytes: Data) -> PTPIPPacket {
        var writer = ByteWriter()
        writer.u32(transactionID)
        writer.bytes(bytes)
        return PTPIPPacket(type: .endData, payload: writer.data)
    }

    static let probeResponse = PTPIPPacket(type: .probeResponse, payload: Data())
}

/// The data blocks libgphoto2 sends with operation 0x9280 (ptp_sony_9280:
/// four 32-bit values, plus two bytes when the first value is 2).
enum SonyTransferMode {
    /// Sent after OpenSession: ptp_sony_9280(params, 0x4, 2, 2, 0, 0, 1, 1).
    static let start: Data = {
        var writer = ByteWriter()
        writer.u32(2); writer.u32(2); writer.u32(0); writer.u32(0)
        writer.u8(1); writer.u8(1)
        return writer.data
    }()

    /// Sent before CloseSession: ptp_sony_9280(params, 0x4, 0, 5, 0, 0, 0, 0).
    static let end: Data = {
        var writer = ByteWriter()
        writer.u32(0); writer.u32(5); writer.u32(0); writer.u32(0)
        return writer.data
    }()
}

/// Parsed packets the camera sends.
struct InitCommandAck: Sendable, Equatable {
    var connectionNumber: UInt32
    var responderGUID: Data
    var responderName: String

    init(payload: Data) throws {
        var reader = ByteReader(payload)
        connectionNumber = try reader.u32()
        responderGUID = try reader.bytes(16)
        responderName = reader.nullTerminatedUTF16().trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct InitFail: Sendable, Equatable {
    var reason: UInt32

    init(payload: Data) throws {
        var reader = ByteReader(payload)
        reason = try reader.u32()
    }

    var explanation: String {
        switch reason {
        case 1: "the camera rejected this Mac"
        case 2: "the camera is busy"
        default: "the camera refused the connection (reason \(reason))"
        }
    }
}

struct OperationResponse: Sendable, Equatable {
    var code: UInt16
    var transactionID: UInt32
    var parameters: [UInt32]

    init(payload: Data) throws {
        var reader = ByteReader(payload)
        code = try reader.u16()
        transactionID = try reader.u32()
        parameters = []
        while reader.remaining >= 4 {
            parameters.append(try reader.u32())
        }
    }
}

struct StartData: Sendable, Equatable {
    var transactionID: UInt32
    var totalLength: UInt64

    init(payload: Data) throws {
        var reader = ByteReader(payload)
        transactionID = try reader.u32()
        totalLength = try reader.u64()
    }
}

/// The payload of a Data or EndData packet: a transaction ID, then file bytes.
struct DataChunk: Sendable, Equatable {
    var transactionID: UInt32
    var bytes: Data

    init(payload: Data) throws {
        var reader = ByteReader(payload)
        transactionID = try reader.u32()
        bytes = reader.rest()
    }
}

enum PTPIPError: LocalizedError, Sendable, Equatable {
    case connectFailed(String)
    case timedOut(String)
    case closedByCamera
    case rejected(String)
    case protocolViolation(String)
    case operationFailed(String, UInt16)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .connectFailed(let detail):
            "Could not connect to the camera: \(detail)."
        case .timedOut(let step):
            "The camera stopped responding while \(step)."
        case .closedByCamera:
            "The camera closed the connection."
        case .rejected(let detail):
            "The camera refused the connection: \(detail)."
        case .protocolViolation(let detail):
            "The camera sent an unexpected reply: \(detail)."
        case .operationFailed(let operation, let code):
            "The camera answered \(operation) with \(PTPResponseCode.name(code))."
        case .cancelled:
            "The import was cancelled."
        }
    }
}
