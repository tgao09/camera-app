import Foundation

extension TakeResult {
    public static let recovered = "recovered"
    /// The drive was unplugged. When it is back, the file may still be saved.
    public static let driveLost = "error: drive unplugged"
    /// The app makes the pictures of this take itself and couldn’t keep up.
    public static let tooSlow = "tooSlow"
    public static let tooSlowNote = "The phone can’t keep up, so the take was stopped. It’s saved."

    /// False when the camera delivered nothing and there is no file.
    public var hasPicture: Bool { videoFrames > 0 }
    public var isError: Bool { endReason.hasPrefix("error") }

    /// What to say after the take. nil = it went as planned.
    public var note: String? {
        if endReason == Self.driveLost {
            return "The drive was unplugged, so the take was stopped. Plug it in again to save what it holds."
        }
        guard hasPicture else {
            return bytes > 0 ? "The take couldn’t be read. Its file is in the library."
                : "Nothing was recorded, because no picture arrived."
        }
        switch endReason {
        case "storageLow": return "The storage is almost full, so the take was stopped. It’s saved."
        case "thermal": return "The phone is too hot, so the take was stopped. It’s saved."
        case Self.tooSlow: return plan.tooSlowNote
        case "interrupted": return "The camera was interrupted, so the take was stopped. It’s saved."
        case _ where isError: return "The take broke off. It’s saved up to that point."
        default:
            guard droppedFrames > 0 else { return nil }
            return droppedFrames == 1 ? "One frame is missing in this take." : "\(droppedFrames) frames are missing in this take."
        }
    }
}

extension [ExposureEntry] {
    /// Only what belongs to the take: the values at its first frame, and every change until its last one.
    /// The camera notes the values a little longer than the file runs.
    public func during(start: Double, seconds: Double) -> [ExposureEntry] {
        var kept = filter { $0.ptsSeconds > start && $0.ptsSeconds < start + seconds }
        if var first = last(where: { $0.ptsSeconds <= start }) {
            first.ptsSeconds = start
            kept.insert(first, at: 0)
        }
        return kept
    }
}

/// Keeps the time left going while the space can't be read.
public struct TimeLeftClock: Hashable, Sendable {
    private struct Known: Hashable, Sendable {
        var seconds: Double
        var at: Double
    }
    private var known: Known?

    public init() {}

    /// `reading` nil = not readable right now. `now` is any clock in seconds.
    public mutating func secondsLeft(_ reading: Double?, now: Double) -> Double? {
        if let reading { known = Known(seconds: reading, at: now) }
        return known.map { max(0, $0.seconds - (now - $0.at)) }
    }

    public mutating func reset() { known = nil }
}

extension VideoMode {
    /// What to record when the fast space can't be used: HEVC with the same shape and frame rate if the lens has it,
    /// otherwise the nearest. nil = this lens offers no HEVC.
    public func hevcInstead(from offered: [VideoMode]) -> VideoMode? {
        func distance(_ other: VideoMode) -> (Int, Int, Double) {
            (other.source == source ? 0 : 1, other.source == .log2 ? 0 : 1, abs(other.rate.value - rate.value))
        }
        // Our own Log is a mode of its own, and never a way out of another one.
        return offered.filter { $0.codec == .hevc10 && ($0.source != .ownLogOpenGate || source == .ownLogOpenGate) && $0 != self }
            .min { distance($0) < distance($1) }
    }
}
