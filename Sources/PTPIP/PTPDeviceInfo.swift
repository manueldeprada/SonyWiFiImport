import Foundation

/// The DeviceInfo dataset (PTP 1.1, section 5.5.1), reduced to what the importer uses.
struct PTPDeviceInfo: Sendable, Equatable {
    static let sonyVendorExtension: UInt32 = 0x0000_0011

    var vendorExtensionID: UInt32
    var operations: Set<UInt16>
    var manufacturer: String
    var model: String

    init(payload: Data) throws {
        var reader = ByteReader(payload)
        _ = try reader.u16()  // StandardVersion
        vendorExtensionID = try reader.u32()
        _ = try reader.u16()  // VendorExtensionVersion
        _ = try reader.ptpString()  // VendorExtensionDesc
        _ = try reader.u16()  // FunctionalMode
        operations = Set(try reader.u16Array())
        _ = try reader.u16Array()  // EventsSupported
        _ = try reader.u16Array()  // DevicePropertiesSupported
        _ = try reader.u16Array()  // CaptureFormats
        _ = try reader.u16Array()  // ImageFormats
        manufacturer = (try? reader.ptpString()) ?? ""
        model = (try? reader.ptpString()) ?? ""
    }

    init(vendorExtensionID: UInt32, operations: Set<UInt16>, manufacturer: String, model: String) {
        self.vendorExtensionID = vendorExtensionID
        self.operations = operations
        self.manufacturer = manufacturer
        self.model = model
    }

    /// In Send to Computer, Sony cameras report the MTP vendor extension with
    /// "Sony Corporation" as the manufacturer.
    var isSony: Bool {
        vendorExtensionID == Self.sonyVendorExtension || manufacturer.localizedCaseInsensitiveContains("sony")
    }

    var supportsSonyTransferMode: Bool {
        isSony && operations.contains(PTPOperation.sonyTransferMode.rawValue)
            && operations.contains(PTPOperation.sonyTransferStatus.rawValue)
    }
}
