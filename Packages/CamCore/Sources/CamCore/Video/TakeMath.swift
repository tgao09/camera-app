import Foundation

/// Finds frames that never arrived by the holes they leave between time stamps.
/// This works because every video mode runs at one fixed frame rate.
public struct FrameGapCounter: Hashable, Sendable {
    public private(set) var missing = 0
    private let framesPerSecond: Double
    private var last: Double?

    public init(rate: FrameRate) { framesPerSecond = rate.value }

    /// Returns false for a frame that isn't newer than the last one. A file can't take such a frame.
    public mutating func see(_ seconds: Double) -> Bool {
        guard seconds.isFinite else { return false }
        if let last {
            guard seconds > last else { return false }
            // The cap keeps a nonsense time stamp from overflowing the count.
            missing += max(0, Int(min((seconds - last) * framesPerSecond, 1e6).rounded()) - 1)
        }
        last = seconds
        return true
    }
}

/// How a player has to turn the picture, as the six numbers of a track transform: x' = ax + cy + tx, y' = bx + dy + ty.
/// The turned picture starts at (0, 0) again, which editors expect.
public struct TrackRotation: Hashable, Sendable {
    public var a, b, c, d, tx, ty: Double

    /// `degrees` is clockwise and snaps to the nearest quarter turn.
    public init(degrees: Double, width: Int, height: Int) {
        let quarters = degrees.isFinite ? Int((degrees.truncatingRemainder(dividingBy: 360) / 90).rounded()) : 0
        let w = Double(width), h = Double(height)
        (a, b, c, d, tx, ty) = switch (quarters + 4) % 4 {
        case 1: (0, 1, -1, 0, h, 0)
        case 2: (-1, 0, 0, -1, w, h)
        case 3: (0, -1, 1, 0, 0, w)
        default: (1, 0, 0, 1, 0, 0)
        }
    }
}
