import Foundation

/// Where inside the destination folder a file goes.
enum FolderLayout: String, CaseIterable, Codable, Sendable, Identifiable {
    case byDate
    case byKind
    case flat

    var id: String { rawValue }

    var title: String {
        switch self {
        case .byDate: "A folder per day"
        case .byKind: "Photos and Videos folders"
        case .flat: "No subfolders"
        }
    }

    func directory(in root: URL, kind: MediaKind, date: Date?, calendar: Calendar = .current) -> URL {
        switch self {
        case .byDate:
            let components = calendar.dateComponents([.year, .month, .day], from: date ?? Date())
            let name = String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
            return root.appendingPathComponent(name, isDirectory: true)
        case .byKind:
            return root.appendingPathComponent(kind == .photo ? "Photos" : "Videos", isDirectory: true)
        case .flat:
            return root
        }
    }
}

/// Identifies a file on a camera independently of where it was saved:
/// the camera's file name, its size and its capture date.
struct ImportedItemKey: Hashable, Codable, Sendable {
    var value: String

    init(_ info: PTPObjectInfo) {
        value = "\(info.filename)|\(info.compressedSize)|\(info.captureDate)"
    }
}

enum ImportNaming {
    enum Resolution: Equatable {
        /// A file with this name and size is already there.
        case alreadyPresent(URL)
        /// Save the download here; the name is free.
        case save(URL)
    }

    /// Removes path separators and leading dots so a camera file name cannot escape the folder or hide itself.
    static func sanitize(_ filename: String) -> String {
        let parts = filename.components(separatedBy: CharacterSet(charactersIn: "/:\\")).filter { !$0.isEmpty }
        var name = parts.joined(separator: "_")
        while name.hasPrefix(".") {
            name.removeFirst()
        }
        return name.isEmpty ? "unnamed" : name
    }

    /// Keeps an existing identical file, otherwise picks "NAME.EXT", "NAME-1.EXT", ...
    static func resolve(filename: String, in directory: URL, expectedSize: UInt64?, fileManager: FileManager = .default) -> Resolution {
        let clean = sanitize(filename)
        let base = (clean as NSString).deletingPathExtension
        let pathExtension = (clean as NSString).pathExtension
        for index in 0... {
            let name = index == 0 ? clean : (pathExtension.isEmpty ? "\(base)-\(index)" : "\(base)-\(index).\(pathExtension)")
            let candidate = directory.appendingPathComponent(name, isDirectory: false)
            guard let attributes = try? fileManager.attributesOfItem(atPath: candidate.path) else {
                return .save(candidate)
            }
            if let expectedSize, (attributes[.size] as? NSNumber)?.uint64Value == expectedSize {
                return .alreadyPresent(candidate)
            }
        }
        fatalError("unreachable")
    }
}
