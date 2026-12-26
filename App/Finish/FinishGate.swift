import Foundation

/// Lets the main thread hold or stop a copy that another queue is making. The copy asks before every frame.
/// `@unchecked Sendable`: every `var` is only touched while `condition` is locked.
final class FinishGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var isPaused: Bool
    private var isCancelledNow = false

    init(isPaused: Bool = false) { self.isPaused = isPaused }

    var isCancelled: Bool { condition.withLock { isCancelledNow } }

    func set(paused: Bool) {
        condition.withLock {
            isPaused = paused
            condition.broadcast()
        }
    }

    /// For good.
    func cancel() {
        condition.withLock {
            isCancelledNow = true
            condition.broadcast()
        }
    }

    /// Waits while the copy is held, and returns how long that was.
    func pass() throws -> Duration {
        let began = ContinuousClock.now
        return try condition.withLock {
            guard isPaused || isCancelledNow else { return .zero }
            while isPaused, !isCancelledNow { condition.wait() }
            guard !isCancelledNow else { throw FinishError.cancelled }
            return ContinuousClock.now - began
        }
    }
}
