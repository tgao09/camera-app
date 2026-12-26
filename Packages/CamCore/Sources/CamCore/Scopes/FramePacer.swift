/// Picks frames out of a stream so that about `perSecond` are left, whatever the frame rate is.
public struct FramePacer: Sendable {
    private let interval: Double
    private var due: Double?

    public init(perSecond: Double) { interval = 1 / perSecond }

    /// `seconds` is the time of the frame.
    public mutating func takes(_ seconds: Double) -> Bool {
        guard seconds.isFinite else { return false }
        // A clock that jumped back would otherwise stop everything until it has caught up.
        if let due, seconds < due - 0.004, seconds > due - 2 * interval { return false }
        // Counted on from the last due time, so the rate stays right when frames don't fall on it.
        if let last = due, abs(seconds - last) < interval {
            due = last + interval
        } else {
            due = seconds + interval
        }
        return true
    }
}
