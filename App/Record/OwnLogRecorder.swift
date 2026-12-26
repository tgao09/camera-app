import AVFoundation
import CamCore
import Foundation
import Metal
import Synchronization

/// Makes the pictures of a take out of the camera's frames. Everything else is up to `OwnLogRecorder`.
protocol TakeFrameMaking: AnyObject, Sendable {
    /// The camera frames it wants.
    var input: FrameKind { get }
    /// Called once, before the take starts. May take a while, so compile shaders here.
    func prepare(for plan: TakePlan) throws -> TakeFrameFormat
    /// Encodes one picture into `output` and attaches its color tags. Called on one serial queue, a frame at a time.
    /// If it throws, `commands` is thrown away and the frame counts as lost. Otherwise it is always committed.
    /// `RecordError.cannotKeepUp` ends the take right there.
    func encode(_ frame: CameraFrame, into output: CVPixelBuffer, commands: any MTLCommandBuffer) throws
}

/// What a `TakeFrameMaking` draws: 10-bit video range, 4:2:0 for HEVC and 4:2:2 for ProRes. The size has to be
/// `TakePlan.fileWidth` by the mode's height.
struct TakeFrameFormat {
    var width: Int
    var height: Int
    var videoSettings: [String: Any]
}

/// Records pictures that the app draws itself: our own Log (WP-50) and baked-in looks (WP-51).
///
/// A camera frame goes to the GPU, and what comes back goes into a `SampleRecorder`, which writes the file, the sound
/// and the result. At most three frames are on the way. One that arrives while all three places are taken is dropped,
/// so the camera's few buffers are never held for long. When too many are lost, the status becomes `.failed`, the
/// engine stops the take, and the result says `TakeResult.tooSlow`.
final class OwnLogRecorder: TakeRecording {
    private enum Phase { case idle, running, stopping, closed }
    private struct Job {
        var rate: FrameRate
        var pool: BayerOutputPool
        var tooSlowNote: String
    }
    /// Why the recorder asked for the end of the take. No problem: it was only too slow.
    private struct Ending { var problem: RecordError? }
    private struct State {
        var phase = Phase.idle
        var job: Job?
        var inFlight = 0
        var arrived = 0
        var gaps = FrameGapCounter(rate: .fps24)
        var skipped = 0                 // came while three others were on the way
        var failed = 0
        var lastFailure: RecordError?
        var lostInFile = 0              // as the sample recorder counts, with frames the writer didn't take
        /// Until the first picture is in the file, opening it holds everything up. Frames lost to that are counted,
        /// but don't end the take. nil = nothing written yet.
        var lostToOpening: Int?
        var ending: Ending?
        var follower: Task<Void, Never>?

        var lost: Int { max(gaps.missing + skipped + failed, lostInFile) }
        /// What counts against the 1%.
        var lostInTheTake: Int { max(0, lost - (lostToOpening ?? gaps.missing + skipped)) }
    }
    /// `@unchecked Sendable`: only handed from one queue to the next.
    private struct Rendered: @unchecked Sendable {
        let buffer: CVPixelBuffer
        let time: CMTime
        let info: FrameInfo
    }
    private struct Sound: @unchecked Sendable { let sample: CMSampleBuffer }

    private let maker: any TakeFrameMaking
    private let sink: SampleRecorder
    private let mostInFlight: Int
    private let gpuPatience: Duration
    private let status = Broadcaster(RecorderStatus.idle)
    private let state = Mutex(State())
    /// Draws, and hands pictures and sound to the writer. So the media queue never waits for either.
    private let queue = DispatchQueue(label: "procam.record.own", qos: .userInteractive, autoreleaseFrequency: .workItem)

    /// `patience` is how long a finished picture may wait for the writer. It costs the camera nothing here.
    /// `gpuPatience` is how long the end of a take waits for the pictures on the GPU.
    /// Tests on a slow Simulator give more of all three.
    init(maker: any TakeFrameMaking, settings: SettingsStore, storage: ProStorage, patience: Duration = .milliseconds(20),
         gpuPatience: Duration = .seconds(2), mostInFlight: Int = 3) {
        self.maker = maker
        self.gpuPatience = gpuPatience
        self.mostInFlight = mostInFlight
        sink = SampleRecorder(settings: settings, storage: storage, patience: patience)
    }

    func statuses() -> AsyncStream<RecorderStatus> { status.stream() }

    // MARK: Start

    func start(_ plan: TakePlan, to url: URL, setup: RecorderSetup) async throws {
        let format = try maker.prepare(for: plan)
        let job = Job(rate: plan.mode.rate,
                      pool: try BayerOutputPool(width: format.width, height: format.height, codec: plan.mode.codec),
                      tooSlowNote: plan.tooSlowNote)
        var setup = setup
        setup.videoSettings = format.videoSettings
        try await sink.start(plan, to: url, setup: setup)
        let statuses = sink.statuses()
        state.withLock {
            $0.job = job
            $0.gaps = FrameGapCounter(rate: plan.mode.rate)
            $0.phase = .running
            $0.follower = Task { [weak self] in
                for await status in statuses { self?.sinkChanged(to: status) }
            }
        }
    }

    private func sinkChanged(to new: RecorderStatus) {
        state.withLock { state in
            // A stream only keeps the newest value, so nothing may follow on a `.failed`.
            guard state.phase == .running, state.ending == nil, new != .idle else { return }
            status.send(new)
            guard case .recording(_, let dropped) = new else { return }
            state.lostInFile = dropped
            endIfTooManyAreLost(&state)
        }
    }

    // MARK: Frames and sound, on the media queue

    func consume(_ frame: CameraFrame) {
        guard frame.kind == maker.input, frame.sampleBuffer.presentationTimeStamp.isNumeric else { return }
        let job: Job? = state.withLock { state in
            guard state.phase == .running, state.ending == nil, state.gaps.see(frame.info.ptsSeconds) else { return nil }
            state.arrived += 1
            guard state.inFlight < mostInFlight else {
                state.skipped += 1
                endIfTooManyAreLost(&state)
                return nil
            }
            state.inFlight += 1
            return state.job
        }
        guard let job else { return }
        queue.async { self.render(frame, job) }
    }

    func consumeAudio(_ sampleBuffer: CMSampleBuffer) {
        let sound = Sound(sample: sampleBuffer)
        queue.async { self.sink.consumeAudio(sound.sample) }
    }

    // MARK: On `queue`

    private func render(_ frame: CameraFrame, _ job: Job) {
        do {
            let output = try job.pool.next()
            guard let commands = GPU.workQueue.makeCommandBuffer() else { throw BayerError.metal("no command buffer") }
            try maker.encode(frame, into: output, commands: commands)
            let rendered = Rendered(buffer: output, time: frame.sampleBuffer.presentationTimeStamp, info: frame.info)
            commands.addCompletedHandler { done in
                let failure = done.status == .completed ? nil
                    : RecordError.notDeveloped(done.error?.localizedDescription ?? "the GPU gave up")
                // One queue commits and the GPU works in that order, so the pictures come back in order too.
                self.queue.async { self.finish(rendered, job, failure: failure) }
            }
            commands.commit()
        } catch {
            frameIsDone(failure: error as? RecordError ?? .notDeveloped(error.localizedDescription))
        }
    }

    private func finish(_ rendered: Rendered, _ job: Job, failure: RecordError?) {
        guard failure == nil, let frame = CameraFrame(rendered: rendered.buffer, at: rendered.time,
                                                      duration: job.rate.frameDuration, info: rendered.info) else {
            return frameIsDone(failure: failure ?? .notDeveloped("no sample buffer"))
        }
        sink.consume(frame)
        state.withLock { if $0.lostToOpening == nil { $0.lostToOpening = $0.gaps.missing + $0.skipped } }
        frameIsDone(failure: nil)
    }

    private func frameIsDone(failure: RecordError?) {
        state.withLock { state in
            state.inFlight -= 1
            // At the end, a frame that is lost only makes the take shorter. iOS stops the GPU when the app goes to the background.
            guard let failure, state.phase == .running else { return }
            if case .cannotKeepUp = failure { return end(&state, problem: nil) }
            state.failed += 1
            if state.lastFailure == nil { Log.error(.record, "frame not drawn", ["reason": failure.reason]) }
            state.lastFailure = failure
            endIfTooManyAreLost(&state)
        }
    }

    /// Inside the lock.
    private func endIfTooManyAreLost(_ state: inout State) {
        guard state.phase == .running, state.ending == nil, let job = state.job,
              OwnPictureRules.losesTooMuch(state.lostInTheTake, of: state.arrived + state.gaps.missing, rate: job.rate) else { return }
        end(&state, problem: state.failed * 2 > state.lostInTheTake ? state.lastFailure : nil)
    }

    /// Inside the lock. The engine hears `.failed` and stops the take, which keeps the file.
    private func end(_ state: inout State, problem: RecordError?) {
        guard state.ending == nil, let job = state.job else { return }
        state.ending = Ending(problem: problem)
        Log.error(.record, "own pictures end the take", [
            "arrived": state.arrived, "missing": state.gaps.missing, "skipped": state.skipped, "failed": state.failed,
            "lostInFile": state.lostInFile, "lostToOpening": state.lostToOpening ?? -1, "reason": problem?.reason ?? "too slow",
        ])
        status.send(.failed(problem?.localizedDescription ?? job.tooSlowNote))
    }

    // MARK: Stop

    func stop(reason: String) async throws -> TakeResult {
        try state.withLock {
            guard $0.phase == .running else { throw RecordError.noTake }
            $0.phase = .stopping
            if $0.ending == nil { status.send(.finishing) }
        }
        let background = await BackgroundTime.begin("Finish own pictures")
        // What is on the GPU belongs to the take, but a hung GPU must not keep the file open.
        let deadline = ContinuousClock.now + gpuPatience
        while state.withLock({ $0.inFlight > 0 }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        let outcome: Result<TakeResult, any Error>
        do { outcome = .success(try await sink.stop(reason: reason)) } catch { outcome = .failure(error) }
        let (ending, lost) = state.withLock { state in
            state.phase = .closed
            state.follower?.cancel()
            return (state.ending, state.lost)
        }
        await background.end()

        var result = try outcome.get()
        result.droppedFrames = max(result.droppedFrames, lost)
        // Heat, a call or the person may have been quicker than the end that was asked for here.
        if let ending, reason.hasPrefix("error") {
            if let problem = ending.problem {
                result.endReason = "error: \(problem.reason)"
            } else if result.endReason == reason {      // otherwise the file broke as well, which matters more
                result.endReason = TakeResult.tooSlow
            }
        }
        status.send(result.isError ? .failed(result.endReason) : .idle)
        return result
    }
}

extension CameraFrame {
    /// A picture that the app has drawn, as `SampleRecorder` takes it. The file gets its color tags from `buffer`.
    init?(rendered buffer: CVPixelBuffer, at time: CMTime, duration: CMTime, info: FrameInfo) {
        var description: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                     formatDescriptionOut: &description)
        guard let description else { return nil }
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                 formatDescription: description, sampleTiming: &timing,
                                                 sampleBufferOut: &sample)
        guard let sample else { return nil }
        self.init(sampleBuffer: sample, pixelBuffer: buffer, kind: .log2YCbCr, colour: .appleLog2, info: info)
    }
}
