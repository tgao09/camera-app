import AVFoundation
import CamCore
import Foundation
import Synchronization

/// Counts frames. Writes nothing, or a few bytes in place of the movie for tests that look at the files.
final class FakeRecorder: TakeRecording {
    private struct Take {
        var plan: TakePlan
        var startedAt: Date
        var frames = 0
        var firstFrame: FrameInfo?
    }
    private let take = Mutex<Take?>(nil)
    private let status = Broadcaster(RecorderStatus.idle)
    private let storage: FakeProStorage?
    private let writesFile: Bool

    /// `storage` loses the space a real take of this mode would use.
    init(storage: FakeProStorage? = nil, writesFile: Bool = false) {
        self.storage = storage
        self.writesFile = writesFile
    }

    func statuses() -> AsyncStream<RecorderStatus> { status.stream() }

    func start(_ plan: TakePlan, to url: URL, setup: RecorderSetup) async throws {
        if writesFile { try Data("not a movie".utf8).write(to: url, options: .withoutOverwriting) }
        take.withLock { $0 = Take(plan: plan, startedAt: Date()) }
        status.send(.arming)
    }

    func consume(_ frame: CameraFrame) {
        let now: Take? = take.withLock { take in
            guard take != nil else { return nil }
            take?.frames += 1
            if take?.firstFrame == nil { take?.firstFrame = frame.info }
            return take
        }
        guard let now else { return }
        let rate = now.plan.mode.rate.value
        if now.plan.usesProStorage { storage?.use(bytes: Int64(StorageEstimate.bytesPerSecond(now.plan.mode) / rate)) }
        // The first frame, then four times a second.
        if (now.frames - 1).isMultiple(of: max(1, Int(rate / 4))) {
            status.send(.recording(seconds: Double(now.frames) / rate, dropped: 0))
        }
    }

    func consumeAudio(_ sampleBuffer: CMSampleBuffer) {}

    func stop(reason: String) async throws -> TakeResult {
        let done: Take? = take.withLock { take in
            defer { take = nil }
            return take
        }
        guard let done else { throw FakeCameraError("No take is running.") }
        status.send(.finishing)
        let seconds = Double(done.frames) / done.plan.mode.rate.value
        let result = TakeResult(plan: done.plan, startedAt: done.startedAt, durationSeconds: seconds,
                                videoFrames: done.frames, droppedFrames: 0, failedAppends: 0,
                                bytes: Int64(StorageEstimate.bytesPerSecond(done.plan.mode) * seconds),
                                firstFrame: done.firstFrame, endReason: reason)
        status.send(.idle)
        return result
    }
}
