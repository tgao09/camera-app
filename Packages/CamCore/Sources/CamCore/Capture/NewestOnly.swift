import Foundation

/// Lets one request through at a time and keeps only the newest of those that arrive meanwhile.
/// A dial sends far more values than a camera can take, and nobody wants to watch it work through the old ones.
public struct NewestOnly<Value> {
    private var waiting: Value?
    private var inFlight: Int?
    private var lastTicket = 0

    public init() {}

    /// A ticket means: send the value now, and call `landed` with the ticket when the camera has taken it.
    /// nil means: something is on its way, so the value waits.
    public mutating func submit(_ value: Value) -> Int? {
        guard inFlight == nil else {
            waiting = value
            return nil
        }
        lastTicket += 1
        inFlight = lastTicket
        return lastTicket
    }

    /// Nothing is on its way and nothing waits.
    public var isIdle: Bool { inFlight == nil }

    /// False for a ticket that has landed already, or that was given out before a reset.
    public func isInFlight(_ ticket: Int) -> Bool { inFlight == ticket }

    /// Returns the value to submit next. A late or repeated ticket changes nothing.
    public mutating func landed(_ ticket: Int) -> Value? {
        guard ticket == inFlight else { return nil }
        inFlight = nil
        defer { waiting = nil }
        return waiting
    }

    /// Forgets everything, for when the camera itself is set up again. Old tickets stay invalid.
    public mutating func reset() {
        waiting = nil
        inFlight = nil
    }
}
