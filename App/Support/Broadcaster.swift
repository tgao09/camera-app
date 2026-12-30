import Foundation
import Synchronization

/// Holds the latest value and sends every change to any number of streams. A slow listener only gets the newest.
/// Safe to call from any queue.
final class Broadcaster<Value: Sendable>: Sendable {
    private struct State {
        var value: Value
        var listeners: [UUID: AsyncStream<Value>.Continuation] = [:]

        mutating func remove(_ ids: [UUID]) { for id in ids { listeners[id] = nil } }
    }
    private let state: Mutex<State>
    /// Listeners that have ended, removed at the next change. They can't take the lock of `state`: Swift reports an end
    /// while it holds the listener's task, and a sender holding `state` may be waiting for that same task.
    private let ended = Mutex<[UUID]>([])

    private func takeEnded() -> [UUID] {
        ended.withLock { ids in
            defer { ids = [] }
            return ids
        }
    }

    init(_ value: Value) { state = Mutex(State(value: value)) }

    deinit { state.withLock { $0.listeners }.values.forEach { $0.finish() } }

    var value: Value { state.withLock { $0.value } }

    func send(_ value: Value) {
        state.withLock { state in
            state.value = value
            state.remove(takeEnded())
            // Inside the lock, so two senders can't deliver their values in the wrong order.
            for listener in state.listeners.values { listener.yield(value) }
        }
    }

    /// Changes the value in one step and sends the result.
    @discardableResult
    func update(_ change: (inout Value) -> Void) -> Value {
        state.withLock { state in
            change(&state.value)
            state.remove(takeEnded())
            for listener in state.listeners.values { listener.yield(state.value) }
            return state.value
        }
    }

    /// The latest value at once, then every change.
    func stream() -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            self?.ended.withLock { $0.append(id) }
        }
        state.withLock { state in
            state.remove(takeEnded())
            state.listeners[id] = continuation
            continuation.yield(state.value)
        }
        return stream
    }
}
