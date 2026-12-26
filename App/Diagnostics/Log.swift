import Foundation
import os

/// The app's diary. It goes to `Documents/Reports/log-<date>.txt` and to the system log, and the last problems
/// go into the report. Callable from any queue, the media queue included: the disk is only touched on the log's own queue.
///
///     Log.error(.camera, "format refused", ["layout": layout.rawValue, "cost": 1.2])
///
/// Never log a name, a place or an Apple ID.
enum Log {
    enum Level: String, Codable, Sendable { case info, warning, error }
    enum Category: String, Codable, Sendable {
        case app, system, settings, files, camera, record, storage, preview, photo, looks, finish, calibration, bench
    }

    static let file = LogFile(folder: { try AppFolders.standard.reports() })

    static func info(_ category: Category, _ message: String, _ values: [String: any Sendable] = [:]) {
        write(.info, category, message, values)
    }
    static func warning(_ category: Category, _ message: String, _ values: [String: any Sendable] = [:]) {
        write(.warning, category, message, values)
    }
    static func error(_ category: Category, _ message: String, _ values: [String: any Sendable] = [:]) {
        write(.error, category, message, values)
    }

    private static func write(_ level: Level, _ category: Category, _ message: String, _ values: [String: any Sendable]) {
        let entry = LogEntry(date: .now, level: level, category: category, message: message, values: values)
        file.append(entry)
        let details = values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        let logger = Logger(subsystem: "app.procam.camera", category: category.rawValue)
        switch level {
        case .info: logger.info("\(message, privacy: .public) \(details, privacy: .public)")
        case .warning: logger.warning("\(message, privacy: .public) \(details, privacy: .public)")
        case .error: logger.error("\(message, privacy: .public) \(details, privacy: .public)")
        }
    }

    /// Writes down why the app is about to crash, for an exception that nothing caught.
    static func recordUncaughtExceptions() {
        NSSetUncaughtExceptionHandler { exception in
            Log.error(.system, "uncaught exception", [
                "exception": exception.name.rawValue,
                "reason": exception.reason ?? "no reason given",
                "stack": exception.callStackSymbols.prefix(20).joined(separator: "\n"),
            ])
            Log.file.flushNow()
        }
    }
}
