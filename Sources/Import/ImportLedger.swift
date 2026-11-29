import Foundation

/// Remembers which camera files were imported, per camera, so that moving or
/// deleting files in the destination folder does not bring them back.
final class ImportLedger: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var entries: [String: Set<String>]

    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sony Wi-Fi Import", isDirectory: true)
            .appendingPathComponent("ImportHistory.json", isDirectory: false)
    }

    init(url: URL = ImportLedger.defaultURL) {
        self.url = url
        guard FileManager.default.fileExists(atPath: url.path) else {
            entries = [:]
            return
        }
        do {
            entries = try JSONDecoder().decode([String: Set<String>].self, from: Data(contentsOf: url))
            AppLog.shared.info("Import history: \(entries.values.reduce(0) { $0 + $1.count }) files from \(entries.count) cameras.")
        } catch {
            entries = [:]
            AppLog.shared.error("Could not read the import history at \(url.path): \(error.localizedDescription)")
        }
    }

    func contains(_ key: ImportedItemKey, camera: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries[camera]?.contains(key.value) ?? false
    }

    func record(_ key: ImportedItemKey, camera: String) {
        lock.lock()
        entries[camera, default: []].insert(key.value)
        let snapshot = entries
        lock.unlock()
        save(snapshot)
    }

    func count(camera: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return entries[camera]?.count ?? 0
    }

    func forget(camera: String) {
        lock.lock()
        entries[camera] = nil
        let snapshot = entries
        lock.unlock()
        save(snapshot)
    }

    func forgetAll() {
        lock.lock()
        entries = [:]
        lock.unlock()
        try? FileManager.default.removeItem(at: url)
    }

    private func save(_ snapshot: [String: Set<String>]) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: url, options: .atomic)
        } catch {
            AppLog.shared.error("Could not save the import history: \(error.localizedDescription)")
        }
    }
}
