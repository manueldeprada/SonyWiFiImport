import Foundation

enum MediaKind: String, Sendable, Codable {
    case photo
    case video
}

/// The ObjectInfo dataset (PTP 1.1, section 5.5.2), reduced to what the importer uses.
struct PTPObjectInfo: Sendable, Equatable {
    static let associationFormat: UInt16 = 0x3001
    /// ObjectCompressedSize is 32-bit; 0xFFFFFFFF means "4 GB or larger".
    static let sizeUnknown: UInt32 = 0xFFFF_FFFF
    /// Fields between ObjectCompressedSize and Filename: ThumbFormat (2 bytes);
    /// ThumbCompressedSize, ThumbPixWidth, ThumbPixHeight, ImagePixWidth,
    /// ImagePixHeight, ImageBitDepth and ParentObject (4 bytes each);
    /// AssociationType (2); AssociationDesc and SequenceNumber (4 each).
    private static let bytesBeforeFilename = 40

    var handle: UInt32
    var storageID: UInt32
    var format: UInt16
    var compressedSize: UInt32
    var filename: String
    var captureDate: String
    var modificationDate: String

    init(handle: UInt32, payload: Data) throws {
        self.handle = handle
        var reader = ByteReader(payload)
        storageID = try reader.u32()
        format = try reader.u16()
        try reader.skip(2)  // ProtectionStatus
        compressedSize = try reader.u32()
        try reader.skip(Self.bytesBeforeFilename)
        filename = try reader.ptpString()
        captureDate = (try? reader.ptpString()) ?? ""
        modificationDate = (try? reader.ptpString()) ?? ""
    }

    init(handle: UInt32, storageID: UInt32 = 0x0001_0001, format: UInt16, compressedSize: UInt32,
         filename: String, captureDate: String = "", modificationDate: String = "") {
        self.handle = handle
        self.storageID = storageID
        self.format = format
        self.compressedSize = compressedSize
        self.filename = filename
        self.captureDate = captureDate
        self.modificationDate = modificationDate
    }

    var knownSize: UInt64? {
        compressedSize == Self.sizeUnknown ? nil : UInt64(compressedSize)
    }

    /// Photos and videos are imported; folders, sidecar XML files and others are not.
    var mediaKind: MediaKind? {
        guard format != Self.associationFormat else { return nil }
        let pathExtension = (filename as NSString).pathExtension.lowercased()
        if Self.photoExtensions.contains(pathExtension) { return .photo }
        if Self.videoExtensions.contains(pathExtension) { return .video }
        if pathExtension.isEmpty {
            switch format {
            case 0x3801, 0x3802, 0x3804, 0x3807, 0x3808, 0x380B, 0x380D, 0xB101: return .photo
            case 0x300A, 0x300B, 0x300C, 0x300D, 0xB982: return .video
            default: return nil
            }
        }
        return nil
    }

    var date: Date? {
        Self.parseDate(captureDate) ?? Self.parseDate(modificationDate)
    }

    static let photoExtensions: Set<String> = ["jpg", "jpeg", "arw", "srf", "sr2", "hif", "heif", "heic", "dng", "png", "tif", "tiff"]
    static let videoExtensions: Set<String> = ["mp4", "mov", "mts", "m2ts", "avi", "m4v", "mpg", "mpeg"]

    /// PTP dates are "YYYYMMDDThhmmss" with optional ".s" and a time zone suffix.
    /// Cameras usually send local time without a zone, so that is read as local time.
    static func parseDate(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 15 else { return nil }
        let base = String(trimmed.prefix(15))
        let rest = trimmed.dropFirst(15).drop { $0 == "." || $0.isNumber }
        var timeZone = TimeZone.current
        if rest.first == "Z" {
            timeZone = TimeZone(secondsFromGMT: 0)!
        } else if let sign = rest.first, sign == "+" || sign == "-" {
            let digits = rest.dropFirst().prefix(4)
            if digits.count == 4, let hours = Int(digits.prefix(2)), let minutes = Int(digits.suffix(2)) {
                let seconds = (hours * 3600 + minutes * 60) * (sign == "-" ? -1 : 1)
                timeZone = TimeZone(secondsFromGMT: seconds) ?? timeZone
            }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd'T'HHmmss"
        return formatter.date(from: base)
    }
}
