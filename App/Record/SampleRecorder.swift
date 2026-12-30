import AVFoundation
import CamCore
import Foundation

/// Writes the camera's own frames to a file and changes nothing in them.
///
/// One recorder makes one take. When a take breaks, the status becomes `.failed`, frames are ignored, and `stop`
/// closes the file and returns the result with the reason. Keep the sound coming until `stop` has returned.
///
/// `@unchecked Sendable`: every variable is only touched inside `lock`. The media queue brings frames and sound,
/// the camera actor starts and stops.
final class SampleRecorder: TakeRecording, @unchecked Sendable {
    private enum Phase { case idle, armed, writing, broken, draining, closed }

    private let settings: SettingsStore
    private let storage: ProStorage
    private let patience: Duration
    private let status = Broadcaster(RecorderStatus.idle)
    private let lock = NSLock()

    private var phase = Phase.idle
    private var failure: RecordError?
    private var plan: TakePlan?
    private var setup: RecorderSetup?
    private var writer: AVAssetWriter?
    private var isOnDrive = false
    /// Nobody else watches the ordinary space while a take was meant for the reserved one.
    private var watchesDisk = false
    private var video: AVAssetWriterInput?
    private var audio: TakeAudio?
    private var earlySound: [CMSampleBuffer] = []

    private var startedAt = Date()
    private var firstTime = CMTime.invalid
    private var lastEnd = CMTime.invalid
    private var firstFrame: FrameInfo?
    private var frames = 0
    private var gaps = FrameGapCounter(rate: .fps24)
    private var notReady = 0
    private var notReadyInARow = 0
    private var failedAppends = 0

    /// `patience` is how long the media queue may wait for the writer. Tests on a busy Mac give more.
    init(settings: SettingsStore, storage: ProStorage, patience: Duration = .milliseconds(5)) {
        self.settings = settings
        self.storage = storage
        self.patience = patience
    }

    func statuses() -> AsyncStream<RecorderStatus> { status.stream() }

    // MARK: Start

    func start(_ plan: TakePlan, to url: URL, setup: RecorderSetup) async throws {
        try lock.withLock {
            guard phase == .idle else { throw RecordError.alreadyUsed }
            guard !setup.videoSettings.isEmpty else { throw RecordError.noSettings }
            try TakeRules.check(plan, url: url, storage: storage)
            let writer = try Self.makeWriter(url, setup)
            // Asked again once the inputs are there, in case iOS only knows by then.
            if plan.usesProStorage, writer.isProVideoStorageSupported {
                do { try useProStorage(writer) } catch where plan.mode.isRAW {}     // `open` asks again
            } else if plan.usesProStorage {
                Log.warning(.record, "no Pro Video Storage before the first frame, asking again then")
            }
            self.plan = plan
            self.setup = setup
            self.writer = writer
            isOnDrive = !TakeRules.isInsidePhone(url)
            gaps = FrameGapCounter(rate: plan.mode.rate)
            phase = .armed
        }
        Log.info(.record, "take armed", ["mode": plan.mode.settingsKey, "settings": "\(setup.videoSettings)",
                                         "metadata": setup.metadata.count, "timeScale": setup.timeScale,
                                         "rotation": setup.rotationDegrees, "proStorage": plan.usesProStorage])
        if plan.usesProStorage { storage.takeStarted() }
        status.send(.arming)
    }

    private static func makeWriter(_ url: URL, _ setup: RecorderSetup) throws -> AVAssetWriter {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = TakeRules.fragmentInterval(for: url)
        if !setup.metadata.isEmpty { writer.metadata = setup.metadata }     // ProRes RAW can't be developed without it
        return writer
    }

    private func useProStorage(_ writer: AVAssetWriter) throws {
        do {
            try ObjC.catching("usesProVideoStorage") { writer.usesProVideoStorage = true }
        } catch {
            throw RecordError.storageRefused
        }
    }

    /// iOS doesn't document whether RAW may go into the reserved space. When it says no in any way, at the start or within
    /// the first two seconds, the take becomes an ordinary file and begins anew. A writer that has failed can't go on.
    private var mayStartAgain: Bool {
        guard let plan, phase == .armed || phase == .writing else { return false }
        return plan.mode.isRAW && plan.usesProStorage && !watchesDisk && Double(frames) < 2 * plan.mode.rate.value
    }

    private func canStartAgain(after error: any Error) -> Bool {
        guard mayStartAgain else { return false }
        return switch RecordError(error) {
        case .storageRefused, .system: true
        default: false
        }
    }

    private func startAgainInOrdinarySpace(with frame: CameraFrame, after error: any Error) throws {
        guard let plan, let setup, let writer else { throw RecordError.noTake }
        Log.warning(.record, "RAW goes to ordinary space, iOS refuses the reserved one",
                    ["error": RecordError(error).reason, "frames": frames])
        guard (DeviceInfo.freeBytes() ?? 0) > RecordGate.diskStartBytes else { throw RecordError.diskFull }
        if writer.status == .writing { writer.cancelWriting() }
        let url = writer.outputURL
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        self.writer = try Self.makeWriter(url, setup)
        (video, audio, firstFrame) = (nil, nil, nil)
        (frames, notReady, notReadyInARow, failedAppends) = (0, 0, 0, 0)
        gaps = FrameGapCounter(rate: plan.mode.rate)
        watchesDisk = true
        try open(with: frame)
    }

    /// The first frame sets the format and the start time of the file.
    private func open(with frame: CameraFrame) throws {
        guard let plan, let setup, let writer else { throw RecordError.noTake }
        let width = CVPixelBufferGetWidth(frame.pixelBuffer), height = CVPixelBufferGetHeight(frame.pixelBuffer)
        guard width == plan.mode.width, height == plan.mode.height else {
            throw RecordError.wrongFrameSize(wanted: "\(plan.mode.width)x\(plan.mode.height)", got: "\(width)x\(height)")
        }
        // Settings made for another mode would scale the picture.
        if let fileWidth = (setup.videoSettings[AVVideoWidthKey] as? NSNumber)?.intValue,
           let fileHeight = (setup.videoSettings[AVVideoHeightKey] as? NSNumber)?.intValue,
           fileWidth != width || fileHeight != height {
            throw RecordError.wrongFrameSize(wanted: "\(width)x\(height)", got: "\(fileWidth)x\(fileHeight) in the settings")
        }
        let began = ContinuousClock.now
        let start = frame.sampleBuffer.presentationTimeStamp

        let video = try ObjC.catching("video input") {
            AVAssetWriterInput(mediaType: .video, outputSettings: setup.videoSettings,
                               sourceFormatHint: frame.sampleBuffer.formatDescription)
        }
        video.expectsMediaDataInRealTime = true
        if setup.timeScale > 0 { try ObjC.catching("mediaTimeScale") { video.mediaTimeScale = setup.timeScale } }
        let turn = TrackRotation(degrees: setup.rotationDegrees, width: width, height: height)
        video.transform = CGAffineTransform(a: turn.a, b: turn.b, c: turn.c, d: turn.d, tx: turn.tx, ty: turn.ty)
        try add(video, to: writer)

        if plan.recordsAudio {
            let audio = try TakeAudio(codec: plan.mode.codec, start: start, early: earlySound)
            try add(audio.input, to: writer)
            self.audio = audio
        }
        if plan.usesProStorage, !watchesDisk, !writer.usesProVideoStorage {
            guard writer.isProVideoStorageSupported else { throw RecordError.storageRefused }
            try useProStorage(writer)
        }
        guard try ObjC.catching("startWriting", { writer.startWriting() }) else { throw RecordError.system(writer.error) }
        try ObjC.catching("startSession") { writer.startSession(atSourceTime: start) }
        self.video = video
        if !mayStartAgain { earlySound = [] }       // a second file needs the same sound
        firstTime = start
        lastEnd = start
        startedAt = Date()
        phase = .writing
        // The media queue waits for this, so a slow start costs frames.
        Log.info(.record, "writer opened", ["took": "\(ContinuousClock.now - began)", "proStorage": writer.usesProVideoStorage])
    }

    private func add(_ input: AVAssetWriterInput, to writer: AVAssetWriter) throws {
        guard writer.canAdd(input) else { throw RecordError.system(writer.error) }
        try ObjC.catching("add input") { writer.add(input) }
    }

    // MARK: Frames and sound, on the media queue

    func consume(_ frame: CameraFrame) {
        lock.withLock {
            guard phase == .armed || phase == .writing, let plan,
                  frame.kind == (plan.mode.isRAW ? .bayer12 : .log2YCbCr),
                  frame.sampleBuffer.presentationTimeStamp.isNumeric else { return }
            do {
                do {
                    if phase == .armed { try open(with: frame) }
                    try write(frame, rate: plan.mode.rate)
                } catch where canStartAgain(after: error) {
                    try startAgainInOrdinarySpace(with: frame, after: error)
                    try write(frame, rate: plan.mode.rate)
                }
                try drainSound()
            } catch where canStartAgain(after: error) {
                // The sound found the writer broken. The next frame begins the second file.
            } catch {
                fail(RecordError(error))
            }
        }
    }

    private func write(_ frame: CameraFrame, rate: FrameRate) throws {
        guard let writer, let video else { return }
        let time = frame.sampleBuffer.presentationTimeStamp
        guard writer.status == .writing else { throw RecordError.system(writer.error) }
        guard gaps.see(time.seconds) else { return }
        guard waitUntilReady(video) else {
            notReady += 1
            notReadyInARow += 1
            if notReady == 1 { Log.warning(.record, "the writer wasn't ready for a frame", ["frame": frames]) }
            // A whole second without a frame isn't a hiccup any more.
            guard Double(notReadyInARow) < rate.value else { throw RecordError.tooSlow }
            sendProgress(rate)
            return
        }
        notReadyInARow = 0
        do {
            guard try ObjC.catching("append video", { video.append(frame.sampleBuffer) }) else {
                throw RecordError.system(writer.error)
            }
        } catch {
            failedAppends += 1
            throw error
        }
        let duration = frame.sampleBuffer.duration
        lastEnd = time + (duration.isNumeric && duration > .zero
            ? duration : CMTime(value: CMTimeValue(rate.seconds), timescale: rate.frames))
        if firstFrame == nil { firstFrame = frame.info }
        frames += 1
        if watchesDisk, frames.isMultiple(of: rate.timecodeBase), (DeviceInfo.freeBytes() ?? 0) < RecordGate.diskStopBytes {
            throw RecordError.diskFull
        }
        sendProgress(rate)
    }

    /// At the first frame, then four times a second. The seconds are counted in written frames, so they match the timecode.
    private func sendProgress(_ rate: FrameRate) {
        guard (frames + notReady - 1).isMultiple(of: max(1, Int(rate.value / 4))) else { return }
        status.send(.recording(seconds: Double(frames) / rate.value, dropped: gaps.missing + notReady))
    }

    /// The one place where the media queue may wait. After `patience`, the frame is dropped and counted.
    private func waitUntilReady(_ input: AVAssetWriterInput) -> Bool {
        let end = ContinuousClock.now + patience
        while !input.isReadyForMoreMediaData {
            guard ContinuousClock.now < end else { return false }
            usleep(250)
        }
        return true
    }

    func consumeAudio(_ sampleBuffer: CMSampleBuffer) {
        lock.withLock {
            guard let plan, plan.recordsAudio else { return }
            if phase == .armed || mayStartAgain {
                // Sound arrives before the picture of the same moment, and long before a steadied one.
                earlySound.append(sampleBuffer)
                let now = sampleBuffer.presentationTimeStamp
                earlySound.removeAll { !((now - $0.presentationTimeStamp).seconds <= 3) }
            } else if !earlySound.isEmpty {
                earlySound = []
            }
            switch phase {
            case .writing, .draining:
                do {
                    audio?.add(sampleBuffer)
                    try drainSound()
                } catch where canStartAgain(after: error) {
                    // The next frame begins the second file, with this sound.
                } catch {
                    fail(RecordError(error))
                }
            case .idle, .armed, .broken, .closed: break
            }
        }
    }

    private func drainSound() throws {
        guard let audio, let writer else { return }
        guard writer.status == .writing else { throw RecordError.system(writer.error) }
        do {
            guard try audio.drain() else { throw RecordError.system(writer.error) }
        } catch {
            failedAppends += 1
            throw error
        }
    }

    private func fail(_ error: RecordError) {
        guard failure == nil else { return }
        failure = error
        // During `stop` the phase stays, and `stop` finds the error.
        if phase != .draining { phase = .broken }
        var values: [String: any Sendable] = ["reason": error.reason, "frames": frames]
        if case .wrongFrameSize(let wanted, let got) = error {
            values["wanted"] = wanted
            values["got"] = got
        }
        Log.error(.record, "take broke", values)
        status.send(.failed(error.localizedDescription))
    }

    // MARK: Stop

    func stop(reason: String) async throws -> TakeResult {
        let plan = try lock.withLock {
            guard let plan, phase == .armed || phase == .writing || phase == .broken else { throw RecordError.noTake }
            if phase == .writing { phase = .draining }
            if failure == nil { status.send(.finishing) }
            return plan
        }
        let background = await BackgroundTime.begin("Finish take")

        // The last words arrive a little later than the last frame.
        let deadline = ContinuousClock.now + .milliseconds(300)
        while !lock.withLock({ isSoundComplete }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(5))
        }
        await close()
        if plan.usesProStorage { storage.takeEnded() }

        let (result, failure) = lock.withLock { (makeResult(plan, reason: reason), self.failure) }
        TakeRules.finished(result, failure: failure, settings: settings)
        if let failure { status.send(.failed(failure.localizedDescription)) } else { status.send(.idle) }
        await background.end()
        return result
    }

    private var isSoundComplete: Bool {
        guard phase == .draining, failure == nil, let audio else { return true }
        do { try drainSound() } catch {
            fail(RecordError(error))
            return true
        }
        return audio.isEmpty && audio.lastEnd.isNumeric && audio.lastEnd >= lastEnd
    }

    /// Closes the file, also after an error, as long as the writer still can.
    private func close() async {
        let writer: AVAssetWriter? = lock.withLock {
            phase = .closed
            earlySound = []
            guard let writer, writer.status == .writing else {
                if frames > 0 { failure = failure ?? .system(self.writer?.error) } else { failure = failure ?? .noFrames }
                return nil
            }
            guard frames > 0 else {
                failure = failure ?? .noFrames
                writer.cancelWriting()      // nothing is in the file yet
                return nil
            }
            if let audio, !audio.isEmpty || audio.lostSeconds > 0 {
                Log.warning(.record, "sound incomplete", ["lostSeconds": audio.lostSeconds, "leftOver": !audio.isEmpty])
            }
            do {
                try ObjC.catching("markAsFinished") {
                    video?.markAsFinished()
                    audio?.input.markAsFinished()
                }
                try ObjC.catching("endSession") { writer.endSession(atSourceTime: lastEnd) }
            } catch {
                failure = failure ?? RecordError(error)
            }
            return writer
        }
        guard let writer else { return }
        let began = ContinuousClock.now
        await withCheckedContinuation { continuation in
            let done = ResumeOnce(continuation)
            if lock.withLock({ isOnDrive }) { done.resume(after: TakeRules.drivePatience) }
            do {
                try ObjC.catching("finishWriting") { writer.finishWriting { done.resume() } }
            } catch {
                done.resume()
            }
        }
        // With Pro Video Storage this includes moving the file out of the reserved space.
        Log.info(.record, "file closed", ["took": "\(ContinuousClock.now - began)", "status": writer.status.rawValue])
        if writer.status != .completed {
            lock.withLock { failure = failure ?? .system(writer.error) }
        }
    }

    private func makeResult(_ plan: TakePlan, reason: String) -> TakeResult {
        TakeResult(plan: plan, startedAt: startedAt, durationSeconds: frames > 0 ? (lastEnd - firstTime).seconds : 0,
                   videoFrames: frames, droppedFrames: gaps.missing + notReady, failedAppends: failedAppends,
                   bytes: writer.map { TakeRules.fileBytes($0.outputURL) } ?? 0, firstFrame: firstFrame,
                   endReason: failure.map { "error: \($0.reason)" } ?? reason)
    }
}
