import Foundation
import Testing
@testable import ProCam

/// A listener that ends while a value is on its way must not stop the sender. It once did, for good: each held the lock
/// the other one needed.
@Test(.timeLimit(.minutes(1))) func listenersCanEndWhileValuesAreSent() async {
    let numbers = Broadcaster(0)
    let sender = Task.detached {
        while !Task.isCancelled { numbers.update { $0 += 1 } }
    }
    for _ in 0..<3000 {
        let listener = Task.detached { for await _ in numbers.stream() {} }
        await Task.yield()
        listener.cancel()
        await listener.value
    }
    sender.cancel()
    await sender.value
    var last: Int?
    for await number in numbers.stream() { last = number; break }
    #expect(last == numbers.value)
}
