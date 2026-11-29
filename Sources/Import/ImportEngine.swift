import Foundation

struct ImportSettings: Sendable, Equatable {
    var destination: URL
    var layout: FolderLayout
    var skipPreviouslyImported: Bool
}

struct ImportProgress: Sendable, Equatable {
    enum Stage: Sendable, Equatable {
        case connecting(attempt: Int)
        case reading(found: Int)
        case downloading
    }

    var stage: Stage
    var cameraName: String?
    /// Files that will be downloaded, after skipping ones imported before.
    var totalFiles = 0
    var completedFiles = 0
    var currentFile = ""
    var currentFileBytes: UInt64 = 0
    var currentFileTotal: UInt64 = 0
    var bytesDone: UInt64 = 0
    var bytesTotal: UInt64 = 0

    var fraction: Double? {
        guard stage == .downloading else { return nil }
        if bytesTotal > 0 { return min(1, Double(bytesDone + currentFileBytes) / Double(bytesTotal)) }
        return totalFiles > 0 ? Double(completedFiles) / Double(totalFiles) : nil
    }
}

struct ImportSummary: Sendable, Equatable {
    var cameraName: String
    var photos = 0
    var videos = 0
    var alreadyImported = 0
    var bytes: UInt64 = 0
    var newFiles: [URL] = []
    var finishedAt = Date()

    var imported: Int { photos + videos }
}

enum ImportError: LocalizedError, Equatable {
    case destinationUnavailable(String)
    case writeFailed(String, String)

    var errorDescription: String? {
        switch self {
        case .destinationUnavailable(let path):
            "The import folder \(path) is not available. Choose another folder or reconnect its disk."
        case .writeFailed(let name, let reason):
            "Could not save \(name): \(reason)"
        }
    }
}

/// Runs one import from a camera that is in Send to Computer. Blocking; call it
/// off the main thread. `cancel()` may be called from any thread.
final class ImportEngine: @unchecked Sendable {
    static let connectAttempts = 3
    static let retryDelay: TimeInterval = 4

    private let lock = NSLock()
    private var session: PTPSession?
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        let session = session
        lock.unlock()
        session?.cancel()
    }

    private var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func run(
        address: String,
        cameraID: String,
        identity: InitiatorIdentity,
        settings: ImportSettings,
        ledger: ImportLedger,
        progress report: @escaping @Sendable (ImportProgress) -> Void
    ) throws -> ImportSummary {
        let log = AppLog.shared
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: settings.destination.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ImportError.destinationUnavailable(settings.destination.path)
        }

        let session = try connect(address: address, identity: identity, report: report)
        defer {
            session.close()
            lock.lock()
            self.session = nil
            lock.unlock()
        }
        let cameraName = session.cameraName.isEmpty ? "camera" : session.cameraName
        log.info("Connected to \(cameraName) at \(address)\(session.deviceInfo?.supportsSonyTransferMode == true ? "; using Sony's transfer start and end sequence" : "").")

        // List the camera's media.
        var state = ImportProgress(stage: .reading(found: 0), cameraName: cameraName)
        report(state)
        let handles = try session.objectHandles()
        var pending: [(info: PTPObjectInfo, kind: MediaKind)] = []
        var summary = ImportSummary(cameraName: cameraName)
        for (index, handle) in handles.enumerated() {
            try checkCancelled()
            let info = try session.objectInfo(handle: handle)
            if let kind = info.mediaKind {
                if settings.skipPreviouslyImported, ledger.contains(ImportedItemKey(info), camera: cameraID) {
                    summary.alreadyImported += 1
                } else {
                    pending.append((info, kind))
                }
            }
            if index % 10 == 0 {
                state.stage = .reading(found: pending.count + summary.alreadyImported)
                report(state)
            }
        }
        if settings.skipPreviouslyImported {
            log.info("\(cameraName) offers \(pending.count + summary.alreadyImported) photos and videos; \(summary.alreadyImported) were imported before.")
        } else {
            log.info("\(cameraName) offers \(pending.count) photos and videos. The import history is off, so only files already in the folder are skipped.")
        }

        // Download.
        state.stage = .downloading
        state.totalFiles = pending.count
        state.bytesTotal = pending.reduce(0) { $0 + ($1.info.knownSize ?? 0) }
        report(state)
        var lastReport = Date.distantPast

        for (info, kind) in pending {
            try checkCancelled()
            let directory = settings.layout.directory(in: settings.destination, kind: kind, date: info.date)
            do {
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                throw ImportError.writeFailed(info.filename, error.localizedDescription)
            }

            state.currentFile = info.filename
            state.currentFileBytes = 0
            state.currentFileTotal = info.knownSize ?? 0

            switch ImportNaming.resolve(filename: info.filename, in: directory, expectedSize: info.knownSize, fileManager: fileManager) {
            case .alreadyPresent(let url):
                log.info("\(url.lastPathComponent) is already in \(directory.lastPathComponent); skipped.")
                ledger.record(ImportedItemKey(info), camera: cameraID)
                summary.alreadyImported += 1
            case .save(let url):
                let bytes = try download(info, to: url, session: session) { received, total in
                    state.currentFileBytes = received
                    state.currentFileTotal = total
                    if Date().timeIntervalSince(lastReport) > 0.1 {
                        lastReport = Date()
                        report(state)
                    }
                }
                ledger.record(ImportedItemKey(info), camera: cameraID)
                summary.newFiles.append(url)
                summary.bytes += bytes
                if kind == .photo { summary.photos += 1 } else { summary.videos += 1 }
                log.info("Saved \(url.path(percentEncoded: false)).")
            }

            state.completedFiles += 1
            state.bytesDone += info.knownSize ?? 0
            state.currentFileBytes = 0
            report(state)
        }

        summary.finishedAt = Date()
        return summary
    }

    // MARK: Steps

    /// The camera accepts one connection at a time, so attempts are sequential
    /// and a failed one is reset before the next.
    private func connect(address: String, identity: InitiatorIdentity, report: @Sendable (ImportProgress) -> Void) throws -> PTPSession {
        var lastError: Error = PTPIPError.connectFailed("no attempt made")
        for attempt in 1...Self.connectAttempts {
            try checkCancelled()
            report(ImportProgress(stage: .connecting(attempt: attempt)))
            do {
                let session = try PTPSession.open(host: address, identity: identity)
                lock.lock()
                self.session = session
                let wasCancelled = cancelled
                lock.unlock()
                if wasCancelled {
                    session.cancel()
                    throw PTPIPError.cancelled
                }
                return session
            } catch let error as PTPIPError {
                if case .rejected = error { throw error }
                if case .cancelled = error { throw error }
                AppLog.shared.info("Attempt \(attempt) to connect failed: \(error.localizedDescription)")
                // A camera that accepts the connection but never answers will not
                // start answering; one retry rules out a fluke.
                if case .timedOut = error, case .timedOut? = lastError as? PTPIPError { throw error }
                lastError = error
            }
            if attempt < Self.connectAttempts {
                try sleep(Self.retryDelay)
            }
        }
        throw lastError
    }

    /// Streams the object into a hidden file next to its destination and moves
    /// it into place when complete, so a half-downloaded file is never left
    /// under the real name.
    private func download(_ info: PTPObjectInfo, to url: URL, session: PTPSession, progress: (UInt64, UInt64) -> Void) throws -> UInt64 {
        let fileManager = FileManager.default
        let partial = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).partial")
        try? fileManager.removeItem(at: partial)
        guard fileManager.createFile(atPath: partial.path, contents: nil) else {
            throw ImportError.writeFailed(info.filename, "the file could not be created")
        }
        var completed = false
        defer {
            if !completed { try? fileManager.removeItem(at: partial) }
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: partial)
        } catch {
            throw ImportError.writeFailed(info.filename, error.localizedDescription)
        }
        let received: UInt64
        do {
            received = try session.downloadObject(handle: info.handle, sink: { chunk in
                do {
                    try handle.write(contentsOf: chunk)
                } catch {
                    throw ImportError.writeFailed(info.filename, error.localizedDescription)
                }
            }, progress: progress)
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        if let expected = info.knownSize, expected != received {
            throw PTPIPError.protocolViolation("\(info.filename) has \(received) bytes, expected \(expected)")
        }

        var attributes: [FileAttributeKey: Any] = [:]
        if let date = info.date {
            attributes[.creationDate] = date
            attributes[.modificationDate] = PTPObjectInfo.parseDate(info.modificationDate) ?? date
        }
        if !attributes.isEmpty {
            try? fileManager.setAttributes(attributes, ofItemAtPath: partial.path)
        }
        do {
            try fileManager.moveItem(at: partial, to: url)
        } catch {
            throw ImportError.writeFailed(info.filename, error.localizedDescription)
        }
        completed = true
        return received
    }

    private func checkCancelled() throws {
        if isCancelled { throw PTPIPError.cancelled }
    }

    private func sleep(_ seconds: TimeInterval) throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            try checkCancelled()
            Thread.sleep(forTimeInterval: 0.1)
        }
    }
}
