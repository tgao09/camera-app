import CoreVideo
import Foundation
import Synchronization
@testable import ProCam

struct TimedOut: Error {}

/// Runs `body` and fails after `seconds`, so a test that waits for something can't use up Mac minutes.
func within<T: Sendable>(_ seconds: Double = 10, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask(operation: body)
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw TimedOut()
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw TimedOut() }
        return first
    }
}

/// Waits until `condition` is true.
@MainActor func eventually(_ seconds: Double = 10, _ condition: () -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(seconds)
    while !condition() {
        guard ContinuousClock.now < end else { throw TimedOut() }
        try await Task.sleep(for: .milliseconds(10))
    }
}

/// Keeps every frame it gets, for tests that look at a few.
final class FrameCollector: FrameConsumer {
    private let list = Mutex<[CameraFrame]>([])
    private let limit: Int
    init(limit: Int) { self.limit = limit }

    func consume(_ frame: CameraFrame) { list.withLock { if $0.count < limit { $0.append(frame) } } }

    func frames() async throws -> [CameraFrame] {
        while true {
            let now = list.withLock { $0 }
            if now.count >= limit { return now }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

/// The 10-bit values at one place of an x420 or x422 frame.
func pixel(of buffer: CVPixelBuffer, x: Int, y: Int) throws -> FakePattern.Pixel {
    struct NoAddress: Error {}
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
          let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { throw NoAddress() }
    let lumaRow = luma + y * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
    let row = CVPixelBufferGetHeightOfPlane(buffer, 1) < CVPixelBufferGetHeight(buffer) ? y / 2 : y
    let chromaRow = chroma + row * CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
    return FakePattern.Pixel(y: lumaRow.load(fromByteOffset: x * 2, as: UInt16.self) >> 6,
                             cb: chromaRow.load(fromByteOffset: x / 2 * 4, as: UInt16.self) >> 6,
                             cr: chromaRow.load(fromByteOffset: x / 2 * 4 + 2, as: UInt16.self) >> 6)
}
