import Foundation

/// A value in a log line. Numbers stay numbers, so a script can work with them.
enum LogValue: Codable, Hashable, Sendable {
    case bool(Bool), int(Int64), double(Double), string(String)

    init(_ value: any Sendable) {
        switch value {
        case let value as Bool: self = .bool(value)
        case let value as any BinaryInteger: self = Int64(exactly: value).map(LogValue.int) ?? .string("\(value)")
        case let value as Double: self = value.isFinite ? .double(value) : .string("\(value)")
        case let value as Float: self = value.isFinite ? .double(Double(value)) : .string("\(value)")
        case let value as String: self = .string(value)
        default: self = .string("\(value)")
        }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else {
            self = .string(try container.decode(String.self))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        }
    }
}

/// One line of the log file.
struct LogEntry: Codable, Hashable, Sendable {
    var time: Date
    var level: Log.Level
    var category: Log.Category
    var message: String
    var values: [String: LogValue]

    init(date: Date, level: Log.Level, category: Log.Category, message: String, values: [String: any Sendable] = [:]) {
        time = date
        self.level = level
        self.category = category
        self.message = message
        self.values = values.mapValues { LogValue($0) }
    }

    private static let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(style))
        }
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            try style.parse(decoder.singleValueContainer().decode(String.self))
        }
        return decoder
    }
}

/// Writes one JSON line per entry, into one file per day.
/// `@unchecked Sendable`: every `var` is only touched on `queue`.
final class LogFile: @unchecked Sendable {
    private let folder: @Sendable () throws -> URL
    private let flushDelay: Double
    private let keepDays: Int
    private let maxBytes: Int
    private let queue = DispatchQueue(label: "procam.log", qos: .utility)

    private let encoder = LogEntry.encoder()
    private var pending = Data()
    private var pendingDate = Date.distantPast
    private var isFlushPlanned = false
    private var lastCleanDay: String?
    private var bytesSinceClean = 0

    init(folder: @escaping @Sendable () throws -> URL, flushDelay: Double = 2, keepDays: Int = 14,
         maxBytes: Int = 20_000_000) {
        self.folder = folder
        self.flushDelay = flushDelay
        self.keepDays = keepDays
        self.maxBytes = maxBytes
    }

    func append(_ entry: LogEntry) {
        queue.async {
            guard var line = try? self.encoder.encode(entry) else { return }
            line.append(UInt8(ascii: "\n"))
            if AppFolders.day(entry.time) != AppFolders.day(self.pendingDate) { self.write() }
            self.pending.append(line)
            self.pendingDate = entry.time
            if entry.level == .error { self.write() } else { self.planFlush() }
        }
    }

    /// Returns when every entry so far is on disk.
    func flush() async {
        await withCheckedContinuation { done in
            queue.async {
                self.write()
                done.resume()
            }
        }
    }

    /// Blocks the caller. Only for the last moment before the app ends.
    func flushNow() { queue.sync { write() } }

    /// The newest warnings and errors, oldest first, one JSON line each. Earlier runs count too.
    func recentProblems(_ limit: Int = 300) async -> [String] {
        await withCheckedContinuation { done in
            queue.async {
                self.write()
                done.resume(returning: self.readProblems(limit))
            }
        }
    }

    // MARK: On `queue`

    private func planFlush() {
        guard !isFlushPlanned else { return }
        isFlushPlanned = true
        queue.asyncAfter(deadline: .now() + flushDelay) {
            self.isFlushPlanned = false
            self.write()
        }
    }

    /// Opens the file each time, because the Files app can delete it between two writes.
    private func write() {
        guard !pending.isEmpty else { return }
        do {
            let day = AppFolders.day(pendingDate)
            let file = try folder().appending(path: "log-\(day).txt", directoryHint: .notDirectory)
            if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: pending)
            bytesSinceClean += pending.count
            pending.removeAll()
            if lastCleanDay != day || bytesSinceClean > maxBytes / 10 {
                try clean(today: file)
                lastCleanDay = day
                bytesSinceClean = 0
            }
        } catch {
            // Most likely a full disk. Tries again with the next entry, but never fills the memory instead.
            if pending.count > 1_000_000 { pending.removeAll() }
        }
    }

    /// Oldest first.
    private func files() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("log-") && $0.pathExtension == "txt" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Leaves a tenth free, which is how much may be written before the next call.
    private func clean(today: URL) throws {
        let limit = maxBytes - maxBytes / 10
        let oldest = AppFolders.day(pendingDate.addingTimeInterval(-Double(keepDays - 1) * 86_400))
        var sizes: [(url: URL, bytes: Int)] = []
        for file in try files() {
            if file.lastPathComponent < "log-\(oldest).txt" {
                try FileManager.default.removeItem(at: file)
            } else {
                let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
                sizes.append((file, (attributes[.size] as? NSNumber)?.intValue ?? 0))
            }
        }
        var total = sizes.reduce(0) { $0 + $1.bytes }
        for file in sizes where total > limit && file.url.lastPathComponent != today.lastPathComponent {
            try FileManager.default.removeItem(at: file.url)
            total -= file.bytes
        }
        if total > limit {
            // One day alone is too big: keep its newest half, from the start of a line.
            let tail = try Data(contentsOf: today).suffix(limit / 2)
            let start = tail.firstIndex(of: UInt8(ascii: "\n")).map { $0 + 1 } ?? tail.endIndex
            try Data(tail[start...]).write(to: today, options: .atomic)
        }
    }

    private func readProblems(_ limit: Int) -> [String] {
        let decoder = LogEntry.decoder()
        var found: [String] = []
        for file in ((try? files()) ?? []).reversed() {
            guard let data = try? Data(contentsOf: file) else { continue }
            for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
                guard found.count < limit else { return found.reversed() }
                guard let entry = try? decoder.decode(LogEntry.self, from: Data(line)), entry.level != .info else { continue }
                found.append(String(decoding: line, as: UTF8.self))
            }
        }
        return found.reversed()
    }
}
