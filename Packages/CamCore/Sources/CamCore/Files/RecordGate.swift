import Foundation

/// Decides whether a take may start, and whether a running one must stop.
public enum RecordGate: Hashable, Sendable {
    /// Seconds until the gate would stop the take. nil = a take is running and the space can't be read right now:
    /// keep recording and count down from the last known value.
    case ready(seconds: Double?)
    case blocked(reason: Reason, fixes: [Fix])      // the best fix first
    case stopNow

    public enum Reason: String, Codable, Sendable {
        case unsupported, notSetUp, unreadable, busy, reservedSpaceLow, diskLow, driveLow
        public var text: String {
            switch self {
            case .unsupported: "This phone has no Pro Video Storage."
            case .notSetUp: "Pro Video Storage isn't set up yet."
            case .unreadable: "Pro Video Storage can't be read."
            case .busy: "Preparing storage."
            case .reservedSpaceLow: "Pro Video Storage is almost full."
            case .diskLow: "There isn't enough free space."
            case .driveLow: "The drive is almost full."
            }
        }
    }

    public enum Fix: String, Codable, Sendable {
        case wait, refill, openSettings, recordHEVC, freeUpSpace, recordToPhone
    }

    // Reserved space: a take that runs out can lose the whole file, so stop early.
    public static let reservedStartBytes: Int64 = 2_000_000_000
    public static let reservedStartSeconds = 20.0
    public static let reservedStopBytes: Int64 = 1_000_000_000
    public static let reservedStopSeconds = 8.0
    // Everything else: the app's folder, or a drive. At high data rates the seconds above count here too.
    public static let diskStartBytes: Int64 = 4_000_000_000
    public static let diskStopBytes: Int64 = 2_000_000_000

    /// `freeDiskBytes` is the free space where the file goes, and only counts for a take outside Pro Video Storage.
    /// `isDrive` changes only what is said and offered.
    public static func check(mode: VideoMode, usesProStorage: Bool, storage: ProStorageState, freeDiskBytes: Int64,
                             isDrive: Bool = false, measuredBytesPerSecond: Double? = nil, isRecording: Bool) -> RecordGate {
        let measured = measuredBytesPerSecond.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        // The cap is far above any drive, and keeps an absurd reading from overflowing below.
        let rate = min(measured ?? StorageEstimate.bytesPerSecond(mode), 1e12)

        func decide(remaining: Int64, start: Int64, stop: Int64, reason: Reason, fixes: [Fix]) -> RecordGate {
            if isRecording ? remaining <= stop : remaining < start {
                return isRecording ? .stopNow : .blocked(reason: reason, fixes: fixes)
            }
            return .ready(seconds: StorageEstimate.seconds(remainingBytes: remaining, reserveBytes: stop, mode: mode,
                                                           measuredBytesPerSecond: rate))
        }

        guard usesProStorage else {
            return decide(remaining: freeDiskBytes,
                          start: max(diskStartBytes, Int64(reservedStartSeconds * rate)),
                          stop: max(diskStopBytes, Int64(reservedStopSeconds * rate)),
                          reason: isDrive ? .driveLow : .diskLow, fixes: [isDrive ? .recordToPhone : .freeUpSpace])
        }
        switch storage.status {
        case .unsupported, .notConfigured, .error:
            if isRecording { return .ready(seconds: nil) }
            return switch storage.status {
            case .unsupported: .blocked(reason: .unsupported, fixes: [.recordHEVC])
            case .notConfigured: .blocked(reason: .notSetUp, fixes: [.openSettings, .recordHEVC])
            default: .blocked(reason: .unreadable, fixes: [.recordHEVC])
            }
        // Our own take makes the storage busy, so that only matters before the start.
        case .busy where !isRecording:
            return .blocked(reason: .busy, fixes: [.wait])
        case .busy where storage.remainingBytes < 0, .ready where storage.remainingBytes < 0:
            // iOS reports -1 for a value it can't read.
            return isRecording ? .ready(seconds: nil) : .blocked(reason: .unreadable, fixes: [.recordHEVC])
        // While iOS makes or resizes the space, its sizes mean nothing. A 0 must not end a good take.
        case .busy where isRecording && storage.initialBytes <= 0:
            return .ready(seconds: nil)
        case .busy, .ready:
            let start = max(reservedStartBytes, Int64(reservedStartSeconds * rate))
            return decide(remaining: storage.remainingBytes,
                          start: start,
                          stop: max(reservedStopBytes, Int64(reservedStopSeconds * rate)),
                          reason: .reservedSpaceLow,
                          // Refilling doesn't help when the whole reservation is too small.
                          fixes: [storage.initialBytes < start ? .openSettings : .refill, .recordHEVC])
        }
    }
}
