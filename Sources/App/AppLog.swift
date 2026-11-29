import Foundation
import Observation
import os

struct LogEntry: Identifiable, Sendable {
    enum Level: Sendable { case info, error }

    let id = UUID()
    let date: Date
    let level: Level
    let message: String
}

/// Logs to the unified system log (subsystem com.manueldeprada.SonyWiFiImport)
/// and to the in-app activity list. Callable from any thread.
final class AppLog: Sendable {
    static let shared = AppLog()

    private let logger = Logger(subsystem: "com.manueldeprada.SonyWiFiImport", category: "app")

    func info(_ message: String) {
        logger.notice("\(message, privacy: .public)")
        publish(LogEntry(date: Date(), level: .info, message: message))
    }

    func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
        publish(LogEntry(date: Date(), level: .error, message: message))
    }

    private func publish(_ entry: LogEntry) {
        // The main queue keeps entries in order.
        DispatchQueue.main.async {
            MainActor.assumeIsolated { ActivityLog.shared.append(entry) }
        }
    }
}

@MainActor
@Observable
final class ActivityLog {
    static let shared = ActivityLog()
    static let capacity = 500

    private(set) var entries: [LogEntry] = []

    func append(_ entry: LogEntry) {
        entries.append(entry)
        if entries.count > Self.capacity {
            entries.removeFirst(entries.count - Self.capacity)
        }
    }

    func clear() {
        entries.removeAll()
    }

    var plainText: String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime]
        formatter.timeZone = .current
        return entries.map { "\(formatter.string(from: $0.date)) \($0.level == .error ? "error: " : "")\($0.message)" }
            .joined(separator: "\n")
    }
}
