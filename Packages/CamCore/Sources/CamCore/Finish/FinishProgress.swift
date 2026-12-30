import Foundation

/// How far a finished copy is, and how long the rest takes.
public struct FinishProgress: Hashable, Sendable {
    public var frames = 0
    public var totalFrames: Int
    public var pixelsPerFrame: Int
    /// The first reading of a shot that is made to stand still. The export itself comes after it.
    public var isMeasuring = false
    /// Time spent on it, without pauses.
    public var workedSeconds = 0.0
    /// Why it doesn't hold still although it should, in plain words.
    public var steadyProblem: String?
    /// From the last copy, until this one has a speed of its own.
    public var usualPixelsPerSecond: Double?

    public init(totalFrames: Int, pixelsPerFrame: Int, usualPixelsPerSecond: Double? = nil) {
        self.totalFrames = totalFrames
        self.pixelsPerFrame = pixelsPerFrame
        self.usualPixelsPerSecond = usualPixelsPerSecond
    }

    public var fraction: Double { totalFrames > 0 ? min(1, Double(frames) / Double(totalFrames)) : 0 }

    /// nil for the first seconds, which say little: the look and the encoder are still starting.
    public var ownPixelsPerSecond: Double? {
        workedSeconds >= 3 && frames > 0 ? Double(frames) * Double(pixelsPerFrame) / workedSeconds : nil
    }

    /// nil = not known yet.
    public var secondsLeft: Double? {
        guard let speed = ownPixelsPerSecond ?? usualPixelsPerSecond, speed > 0 else { return nil }
        return Double(max(0, totalFrames - frames)) * Double(pixelsPerFrame) / speed
    }

    /// "42%, about 3 min left"
    public var text: String {
        if isMeasuring { return "Following the picture, \(Int(fraction * 100))%" }
        let percent = "\(Int(fraction * 100))%"
        guard let secondsLeft, secondsLeft.isFinite else { return percent }
        if secondsLeft < 60 { return "\(percent), less than a minute left" }
        let minutes = Int(min((secondsLeft / 60).rounded(), 5_999))
        return minutes < 90 ? "\(percent), about \(minutes) min left" : "\(percent), about \((minutes + 30) / 60) hours left"
    }
}
