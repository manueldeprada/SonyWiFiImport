import Foundation
import Testing

@Suite("PTP/IP packets")
struct PTPIPPacketTests {
    let guid = Data([0xFF, 0xFF, 0x52, 0x54, 0x00, 0xB6, 0xFD, 0xA9, 0xFF, 0xFF, 0x52, 0x3C, 0x28, 0x07, 0xA9, 0x3A])

    @Test func initCommandRequestMatchesTheOriginalAppBytes() {
        // The original app sent exactly this request, and the camera accepted it.
        let packet = PTPIPRequest.initCommand(guid: guid, name: "Mac").encoded()
        // Length 36, type 1, GUID, "Mac" in UTF-16LE, terminator, version 1.0.
        let hex = "24000000" + "01000000" + "ffff525400b6fda9ffff523c2807a93a" + "4d0061006300" + "0000" + "00000100"
        let expected = Data(hexString: hex)!
        #expect(packet == expected)
    }

    @Test func operationRequestLayout() throws {
        let packet = PTPIPRequest.operation(.getObjectHandles, transactionID: 7, parameters: [0xFFFF_FFFF, 0, 0]).encoded()
        var reader = ByteReader(packet)
        #expect(try reader.u32() == UInt32(packet.count))
        #expect(try reader.u32() == PTPIPPacketType.operationRequest.rawValue)
        #expect(try reader.u32() == 1)  // data phase
        #expect(try reader.u16() == 0x1007)
        #expect(try reader.u32() == 7)
        #expect(try reader.u32() == 0xFFFF_FFFF)
        #expect(try reader.u32() == 0)
        #expect(try reader.u32() == 0)
        #expect(reader.remaining == 0)
    }

    @Test func parsesInitCommandAck() throws {
        var writer = ByteWriter()
        writer.u32(3)
        writer.bytes(Data(repeating: 0xAB, count: 16))
        writer.nullTerminatedUTF16("ILCE-6400")
        writer.u32(PTPIPRequest.protocolVersion)
        let ack = try InitCommandAck(payload: writer.data)
        #expect(ack.connectionNumber == 3)
        #expect(ack.responderName == "ILCE-6400")
        #expect(ack.responderGUID == Data(repeating: 0xAB, count: 16))
    }

    @Test func startDataHas64BitLength() throws {
        var writer = ByteWriter()
        writer.u32(9)
        writer.u64(5_000_000_000)
        let start = try StartData(payload: writer.data)
        #expect(start.transactionID == 9)
        #expect(start.totalLength == 5_000_000_000)
    }

    @Test func headerRejectsShortAndUnknownPackets() {
        var short = ByteWriter()
        short.u32(4)
        short.u32(1)
        #expect(throws: PTPIPError.self) { try PTPIPPacket.parseHeader(short.data) }
        var unknown = ByteWriter()
        unknown.u32(8)
        unknown.u32(99)
        #expect(throws: PTPIPError.self) { try PTPIPPacket.parseHeader(unknown.data) }
    }

    @Test func dataOutTransaction() throws {
        // OperationRequest with data phase 2, then StartData and EndData, as libgphoto2's ptp_ptpip_senddata.
        let request = PTPIPRequest.operation(.sonyTransferMode, transactionID: 5, parameters: [4], sendsData: true)
        #expect(request.payload == Data(hexString: "02000000" + "8092" + "05000000" + "04000000"))
        let start = PTPIPRequest.startData(transactionID: 5, length: 16).encoded()
        #expect(start == Data(hexString: "14000000" + "09000000" + "05000000" + "1000000000000000"))
        let end = PTPIPRequest.endData(transactionID: 5, bytes: SonyTransferMode.end).encoded()
        #expect(end == Data(hexString: "1c000000" + "0c000000" + "05000000" + "00000000050000000000000000000000"))
    }

    @Test func sonyTransferModeBlocks() {
        // ptp_sony_9280(params, 0x4, 2, 2, 0, 0, 1, 1): 16 + 2 bytes.
        #expect(SonyTransferMode.start == Data(hexString: "02000000020000000000000000000000" + "0101"))
        // ptp_sony_9280(params, 0x4, 0, 5, 0, 0, 0, 0): 16 bytes.
        #expect(SonyTransferMode.end.count == 16)
    }

    @Test func parsesDeviceInfo() throws {
        var writer = ByteWriter()
        writer.u16(100)
        writer.u32(6)  // MTP vendor extension, as in Send to Computer
        writer.u16(100)
        writer.u8(0)
        writer.u16(0)
        let operations: [UInt16] = [0x1001, 0x1002, 0x9280, 0x9281]
        writer.u32(UInt32(operations.count))
        operations.forEach { writer.u16($0) }
        for _ in 0..<4 { writer.u32(0) }  // events, properties, capture and image formats
        for text in ["Sony Corporation", "ILCE-6400"] {
            writer.u8(UInt8(text.utf16.count + 1))
            writer.nullTerminatedUTF16(text)
        }
        let info = try PTPDeviceInfo(payload: writer.data)
        #expect(info.model == "ILCE-6400")
        #expect(info.isSony)
        #expect(info.supportsSonyTransferMode)
        let other = PTPDeviceInfo(vendorExtensionID: 6, operations: [0x9280, 0x9281], manufacturer: "Other", model: "X")
        #expect(!other.supportsSonyTransferMode)
    }

    @Test func truncatedPayloadThrowsInsteadOfCrashing() {
        #expect(throws: (any Error).self) { try OperationResponse(payload: Data([0x01])) }
        #expect(throws: (any Error).self) { try InitCommandAck(payload: Data(count: 10)) }
    }
}

@Suite("Object info")
struct ObjectInfoTests {
    static func dataset(format: UInt16, size: UInt32, filename: String, captureDate: String) -> Data {
        var writer = ByteWriter()
        writer.u32(0x0001_0001)  // StorageID
        writer.u16(format)
        writer.u16(0)  // ProtectionStatus
        writer.u32(size)
        writer.bytes(Data(count: 40))
        for text in [filename, captureDate, ""] {
            if text.isEmpty {
                writer.u8(0)
            } else {
                writer.u8(UInt8(text.utf16.count + 1))
                writer.nullTerminatedUTF16(text)
            }
        }
        writer.u8(0)  // Keywords
        return writer.data
    }

    @Test func parsesAPhoto() throws {
        let info = try PTPObjectInfo(handle: 0x10, payload: Self.dataset(format: 0x3801, size: 8_224_768, filename: "DSC00734.JPG", captureDate: "20261129T032419"))
        #expect(info.filename == "DSC00734.JPG")
        #expect(info.knownSize == 8_224_768)
        #expect(info.mediaKind == .photo)
        let date = try #require(info.date)
        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        #expect(components.year == 2026 && components.month == 11 && components.day == 29)
        #expect(components.hour == 3 && components.minute == 24 && components.second == 19)
    }

    @Test func classifiesMedia() {
        func kind(_ name: String, _ format: UInt16 = 0x3000) -> MediaKind? {
            PTPObjectInfo(handle: 1, format: format, compressedSize: 1, filename: name).mediaKind
        }
        #expect(kind("DSC00001.ARW") == .photo)
        #expect(kind("C0001.MP4") == .video)
        #expect(kind("C0001M01.XML") == nil)
        #expect(kind("DCIM", PTPObjectInfo.associationFormat) == nil)
        #expect(kind("NOEXT", 0x3801) == .photo)
    }

    @Test func largeFilesHaveUnknownSize() {
        let info = PTPObjectInfo(handle: 1, format: 0x300B, compressedSize: 0xFFFF_FFFF, filename: "C0001.MP4")
        #expect(info.knownSize == nil)
    }

    @Test func datesWithTimeZones() throws {
        let utc = try #require(PTPObjectInfo.parseDate("20260101T120000Z"))
        #expect(utc == Date(timeIntervalSince1970: 1_767_268_800))
        let offset = try #require(PTPObjectInfo.parseDate("20260101T130000+0100"))
        #expect(offset == utc)
        #expect(PTPObjectInfo.parseDate("") == nil)
        #expect(PTPObjectInfo.parseDate("garbage") == nil)
    }
}

@Suite("SSDP")
struct SSDPTests {
    /// Captured from an ILCE-6400 in Send to Computer.
    static let notify = """
        NOTIFY * HTTP/1.1\r
        HOST: 239.255.255.250:1900\r
        CACHE-CONTROL: max-age=1800\r
        LOCATION: http://192.168.1.27:1900/DeviceDescription.xml\r
        NT: urn:microsoft-com:device:mtp:1\r
        NTS: ssdp:alive\r
        SERVER: FedoraCore/2 UPnP/1.0 MINT-X/1.9.1\r
        USN: uuid:00000000-0001-0010-8000-d44da4bd1dc3::urn:microsoft-com:device:mtp:1\r
        X-AV-Server-Info: av=5.0; hn=""; cn="Sony Corporation"; mn="SonyImagingDevice"; mv="1.0";\r
        \r

        """

    @Test func recognizesTheCamera() throws {
        let message = try #require(SSDPMessage(Self.notify))
        let announcement = try #require(CameraAnnouncement(message, from: "192.168.1.27"))
        #expect(announcement.cameraID == "00000000-0001-0010-8000-d44da4bd1dc3")
        #expect(announcement.address == "192.168.1.27")
        #expect(!announcement.isLeaving)
    }

    @Test func ignoresOtherAnnouncementsOfTheSameCamera() throws {
        let rootDevice = Self.notify
            .replacingOccurrences(of: "NT: urn:microsoft-com:device:mtp:1", with: "NT: upnp:rootdevice")
        let message = try #require(SSDPMessage(rootDevice))
        #expect(CameraAnnouncement(message, from: "192.168.1.27") == nil)
    }

    @Test func ignoresNonSonyMTPDevices() throws {
        let other = Self.notify.replacingOccurrences(of: "Sony Corporation", with: "Other Corp")
            .replacingOccurrences(of: "SonyImagingDevice", with: "Phone")
        let message = try #require(SSDPMessage(other))
        #expect(CameraAnnouncement(message, from: "192.168.1.5") == nil)
    }

    @Test func byebyeMeansLeaving() throws {
        let byebye = Self.notify.replacingOccurrences(of: "ssdp:alive", with: "ssdp:byebye")
        let message = try #require(SSDPMessage(byebye))
        let announcement = try #require(CameraAnnouncement(message, from: "192.168.1.27"))
        #expect(announcement.isLeaving)
    }

    @Test func searchResponseCounts() throws {
        let response = Self.notify
            .replacingOccurrences(of: "NOTIFY * HTTP/1.1", with: "HTTP/1.1 200 OK")
            .replacingOccurrences(of: "NT: ", with: "ST: ")
        let message = try #require(SSDPMessage(response))
        #expect(message.kind == .searchResponse)
        #expect(CameraAnnouncement(message, from: "192.168.1.27") != nil)
    }

    @Test func searchRequestFormat() {
        let text = SSDPMessage.search(for: SSDP.sendToComputerType)
        #expect(text.hasPrefix("M-SEARCH * HTTP/1.1\r\n"))
        #expect(text.contains("ST: urn:microsoft-com:device:mtp:1\r\n"))
        #expect(text.hasSuffix("\r\n\r\n"))
    }
}

@Suite("Import planning")
struct ImportPlanTests {
    @Test func folderLayouts() {
        let root = URL(fileURLWithPath: "/tmp/root", isDirectory: true)
        var components = DateComponents()
        components.year = 2026; components.month = 3; components.day = 7; components.hour = 12
        let date = Calendar.current.date(from: components)!
        #expect(FolderLayout.byDate.directory(in: root, kind: .photo, date: date).lastPathComponent == "2026-03-07")
        #expect(FolderLayout.byKind.directory(in: root, kind: .video, date: date).lastPathComponent == "Videos")
        #expect(FolderLayout.flat.directory(in: root, kind: .photo, date: date) == root)
    }

    @Test func sanitizesNames() {
        #expect(ImportNaming.sanitize("../../etc/passwd") == "_.._etc_passwd")
        #expect(ImportNaming.sanitize(".hidden.JPG") == "hidden.JPG")
        #expect(ImportNaming.sanitize("") == "unnamed")
    }

    @Test func resolvesExistingFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let existing = directory.appendingPathComponent("DSC00001.JPG")
        try Data(count: 10).write(to: existing)

        #expect(ImportNaming.resolve(filename: "DSC00001.JPG", in: directory, expectedSize: 10) == .alreadyPresent(existing))
        #expect(ImportNaming.resolve(filename: "DSC00001.JPG", in: directory, expectedSize: 11)
            == .save(directory.appendingPathComponent("DSC00001-1.JPG")))
        #expect(ImportNaming.resolve(filename: "DSC00002.JPG", in: directory, expectedSize: 10)
            == .save(directory.appendingPathComponent("DSC00002.JPG")))
    }

    @Test func ledgerKeyIgnoresTheHandle() {
        let a = PTPObjectInfo(handle: 1, format: 0x3801, compressedSize: 5, filename: "A.JPG", captureDate: "20260101T000000")
        let b = PTPObjectInfo(handle: 99, format: 0x3801, compressedSize: 5, filename: "A.JPG", captureDate: "20260101T000000")
        #expect(ImportedItemKey(a) == ImportedItemKey(b))
    }
}
