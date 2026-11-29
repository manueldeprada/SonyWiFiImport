import Foundation

/// Appends little-endian values, the byte order PTP and PTP/IP use on the wire.
struct ByteWriter {
    private(set) var data = Data()

    mutating func u8(_ value: UInt8) {
        data.append(value)
    }

    mutating func u16(_ value: UInt16) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    mutating func u32(_ value: UInt32) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    mutating func u64(_ value: UInt64) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    mutating func bytes(_ value: Data) {
        data.append(value)
    }

    /// UTF-16LE code units followed by a 16-bit zero, as in the PTP/IP init packets.
    mutating func nullTerminatedUTF16(_ value: String) {
        for unit in value.utf16 {
            u16(unit)
        }
        u16(0)
    }
}

struct ByteReaderError: Error, CustomStringConvertible {
    let description: String
}

/// Reads little-endian values with bounds checks, so a malformed packet
/// throws instead of trapping.
struct ByteReader {
    private let data: Data
    private(set) var offset = 0

    init(_ data: Data) {
        // Re-base slices so that offsets start at zero.
        self.data = Data(data)
    }

    var remaining: Int { data.count - offset }

    mutating func u8() throws -> UInt8 {
        try ensure(1)
        defer { offset += 1 }
        return data[offset]
    }

    mutating func u16() throws -> UInt16 {
        try ensure(2)
        defer { offset += 2 }
        return UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
    }

    mutating func u32() throws -> UInt32 {
        try ensure(4)
        var value: UInt32 = 0
        for index in 0..<4 {
            value |= UInt32(data[offset + index]) << (8 * index)
        }
        offset += 4
        return value
    }

    mutating func u64() throws -> UInt64 {
        let low = UInt64(try u32())
        let high = UInt64(try u32())
        return high << 32 | low
    }

    mutating func bytes(_ count: Int) throws -> Data {
        try ensure(count)
        defer { offset += count }
        return data.subdata(in: offset..<(offset + count))
    }

    mutating func skip(_ count: Int) throws {
        try ensure(count)
        offset += count
    }

    mutating func rest() -> Data {
        defer { offset = data.count }
        return data.subdata(in: offset..<data.count)
    }

    /// A PTP string: one byte with the number of UTF-16 code units including
    /// the terminating zero, then the code units. A count of zero is the empty string.
    mutating func ptpString() throws -> String {
        let count = Int(try u8())
        guard count > 0 else { return "" }
        var units: [UInt16] = []
        units.reserveCapacity(count)
        for _ in 0..<count {
            units.append(try u16())
        }
        if units.last == 0 {
            units.removeLast()
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// A PTP array of 16-bit values: a 32-bit count, then the values.
    mutating func u16Array() throws -> [UInt16] {
        let count = Int(try u32())
        guard count <= remaining / 2 else {
            throw ByteReaderError(description: "array of \(count) values in \(remaining) bytes")
        }
        return try (0..<count).map { _ in try u16() }
    }

    /// UTF-16LE code units up to a zero unit or the end of the data.
    mutating func nullTerminatedUTF16() -> String {
        var units: [UInt16] = []
        while remaining >= 2, let unit = try? u16() {
            if unit == 0 { break }
            units.append(unit)
        }
        return String(decoding: units, as: UTF16.self)
    }

    private func ensure(_ count: Int) throws {
        guard count >= 0, offset + count <= data.count else {
            throw ByteReaderError(description: "needed \(count) bytes at offset \(offset), have \(data.count - offset)")
        }
    }
}

extension Data {
    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }

    init?(hexString: String) {
        let characters = Array(hexString.utf8)
        guard characters.count.isMultiple(of: 2) else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(characters.count / 2)
        var index = 0
        while index < characters.count {
            guard let byte = UInt8(String(decoding: characters[index..<index + 2], as: UTF8.self), radix: 16) else {
                return nil
            }
            bytes.append(byte)
            index += 2
        }
        self.init(bytes)
    }
}
