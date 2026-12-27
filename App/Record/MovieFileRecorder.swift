import AVFoundation
import CamCore
import Foundation

/// The fallback for a phone where the writer path fails: iOS records the file by itself, and no frame passes through the app.
/// The camera actor owns the output and sets its connection's rotation. One recorder makes one take.
///
/// `@unchecked Sendable`: every variable is only touched inside `lock`.
final class MovieFileRecorder: NSObject, TakeRecording, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable {
    private enum Phase { case idle, recording, stopping, closed }

    private let settings: SettingsStore
    private let storage: ProStorage
    private let status = Broadcaster(RecorderStatus.idle)
    private let lock = NSLock()

    private var phase = Phase.idle
    private var output: AVCaptureMovieFileOutput?
    private var plan: TakePlan?
    private var url: URL?
    private var isOnDrive = false
    private var startedAt: Date?
    private var hasEnded = false
    private var failure: RecordError?
    private var waiting: ResumeOnce?

    init(settings: SettingsStore, storage: ProStorage) {
        self.settings = settings
        self.storage = storage
    }

    func statuses() -> AsyncStream<RecorderStatus> { status.stream() }
    func consume(_ frame: CameraFrame) {}
    func consumeAudio(_ sampleBuffer: CMSampleBuffer) {}

    // MARK: Start

    func start(_ plan: TakePlan, to url: URL, setup: RecorderSetup) async throws {
        guard let output = setup.movieOutput, let connection = output.connection(with: .video),
              connection.isActive, connection.isEnabled else { throw RecordError.noMovieOutput }
        try TakeRules.check(plan, url: url, storage: storage)
        if let format = connection.inputPorts.first(where: { $0.mediaType == .video })?.formatDescription {
            let size = CMVideoFormatDescriptionGetDimensions(format)
            guard Int(size.width) == plan.mode.width, Int(size.height) == plan.mode.height else {
                throw RecordError.wrongFrameSize(wanted: "\(plan.mode.width)x\(plan.mode.height)", got: "\(size.width)x\(size.height)")
            }
        }
        try configure(output, connection, plan: plan, url: url, metadata: setup.metadata)
        try lock.withLock {
            guard phase == .idle else { throw RecordError.alreadyUsed }
            phase = .recording
            self.output = output
            self.plan = plan
            self.url = url
            isOnDrive = !TakeRules.isInsidePhone(url)
        }
        status.send(.arming)
        do {
            try ObjC.catching("startRecording") { output.startRecording(to: url, recordingDelegate: self) }
        } catch {
            lock.withLock { phase = .closed }
            status.send(.failed(error.localizedDescription))
            throw error
        }
        if plan.usesProStorage { storage.takeStarted() }
        followProgress()
    }

    private func configure(_ output: AVCaptureMovieFileOutput, _ connection: AVCaptureConnection, plan: TakePlan, url: URL,
                           metadata: [AVMetadataItem]) throws {
        let codec = plan.mode.codec.avCodec
        guard output.availableVideoCodecTypes.contains(codec) else {
            throw RecordError.codecNotOffered(plan.mode.codec)
        }
        try ObjC.catching("setOutputSettings") {
            output.setOutputSettings([AVVideoCodecKey: codec.rawValue], for: connection)
        }
        output.movieFragmentInterval = TakeRules.fragmentInterval(for: url)
        output.metadata = metadata.isEmpty ? nil : metadata
        // After the codec, because support depends on the current settings.
        if plan.usesProStorage, !output.isProVideoStorageSupported {
            guard plan.mode.isRAW else { throw RecordError.storageRefused }
            try reserveBeforeRAW(output, connection, codec: codec)
        }
        if output.usesProVideoStorage != plan.usesProStorage {
            do {
                try ObjC.catching("usesProVideoStorage") { output.usesProVideoStorage = plan.usesProStorage }
            } catch {
                throw RecordError.storageRefused
            }
        }
        output.connection(with: .audio)?.isEnabled = plan.recordsAudio
        Log.info(.record, "movie file armed", ["mode": plan.mode.settingsKey, "proStorage": plan.usesProStorage,
                                               "settings": "\(output.outputSettings(for: connection))"])
    }

    /// iOS may only say yes to the reserved space while an ordinary ProRes is set, so it is turned on first and RAW comes after.
    private func reserveBeforeRAW(_ output: AVCaptureMovieFileOutput, _ connection: AVCaptureConnection, codec: AVVideoCodecType) throws {
        let helper = AVVideoCodecType.proRes422HQ
        guard output.availableVideoCodecTypes.contains(helper) else { throw RecordError.storageRefused }
        do {
            try ObjC.catching("setOutputSettings 422") { output.setOutputSettings([AVVideoCodecKey: helper.rawValue], for: connection) }
            guard output.isProVideoStorageSupported else { throw RecordError.storageRefused }
            try ObjC.catching("usesProVideoStorage before RAW") { output.usesProVideoStorage = true }
            try ObjC.catching("setOutputSettings RAW") { output.setOutputSettings([AVVideoCodecKey: codec.rawValue], for: connection) }
        } catch {
            Log.warning(.record, "RAW movie file without reserved space", ["error": "\(error)"])
            throw RecordError.storageRefused
        }
        Log.info(.record, "RAW movie file, space first", ["supported": output.isProVideoStorageSupported, "uses": output.usesProVideoStorage])
    }

    /// Four times a second, from the length of the file and not from a clock.
    private func followProgress() {
        Task { [weak self] in
            while self?.reportProgress() == true { try? await Task.sleep(for: .milliseconds(250)) }
        }
    }

    /// False once the take is over.
    private func reportProgress() -> Bool {
        // Asked outside the lock, because the callbacks below need the lock too.
        guard let output = lock.withLock({ self.output }) else { return false }
        let seconds = output.recordedDuration.seconds
        return lock.withLock {
            guard phase == .recording, !hasEnded else { return false }
            // iOS doesn't say how many frames it drops. The result has the number.
            if startedAt != nil, seconds.isFinite { status.send(.recording(seconds: seconds, dropped: 0)) }
            return true
        }
    }

    // MARK: What iOS reports

    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL,
                    from connections: [AVCaptureConnection]) {
        lock.withLock { startedAt = Date() }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: (any Error)?) {
        let isUsable = (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool ?? false
        if let error {
            Log.warning(.record, "movie file ended with an error", ["error": "\(error)", "usable": isUsable])
        }
        let (waiting, wasStopped) = lock.withLock {
            hasEnded = true
            if let error, !isUsable { failure = failure ?? .system(error) }
            return (self.waiting, phase == .stopping)
        }
        waiting?.resume()
        // Tells the camera to call `stop`, which returns a good take if the file is fine.
        if !wasStopped { status.send(.failed(RecordError(error ?? RecordError.endedByItself).localizedDescription)) }
    }

    // MARK: Stop

    func stop(reason: String) async throws -> TakeResult {
        let (output, plan, url) = try lock.withLock {
            guard phase == .recording, let output, let plan, let url else { throw RecordError.noTake }
            phase = .stopping
            return (output, plan, url)
        }
        status.send(.finishing)
        let background = await BackgroundTime.begin("Finish take")
        await withCheckedContinuation { continuation in
            let done = ResumeOnce(continuation)
            let (hasEnded, isOnDrive) = lock.withLock {
                waiting = done
                return (self.hasEnded, self.isOnDrive)
            }
            if isOnDrive { done.resume(after: TakeRules.drivePatience) }
            if hasEnded { return done.resume() }
            do {
                try ObjC.catching("stopRecording") { output.stopRecording() }
            } catch {
                lock.withLock { failure = failure ?? RecordError(error) }
                done.resume()
            }
        }
        if plan.usesProStorage { storage.takeEnded() }

        let result = await inspect(plan, url: url, reason: reason)
        let failure = lock.withLock {
            phase = .closed
            return self.failure
        }
        TakeRules.finished(result, failure: failure, settings: settings)
        if let failure { status.send(.failed(failure.localizedDescription)) } else { status.send(.idle) }
        await background.end()
        return result
    }

    /// iOS reports neither frames nor their size, so the finished file is asked.
    private func inspect(_ plan: TakePlan, url: URL, reason: String) async -> TakeResult {
        var seconds = 0.0, frames = 0, dropped = 0
        do {
            // iOS gave no answer in time, so the file can't be read either.
            guard lock.withLock({ hasEnded || failure != nil }) else { throw RecordError.tooSlow }
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw RecordError.noFrames }
            let (size, average, range) = try await track.load(.naturalSize, .nominalFrameRate, .timeRange)
            seconds = range.duration.seconds.isFinite ? range.duration.seconds : 0
            frames = Int((Double(average) * seconds).rounded())
            dropped = max(0, Int((seconds * plan.mode.rate.value).rounded()) - frames)
            let width = Int(size.width.rounded()), height = Int(size.height.rounded())
            if width != plan.mode.width || height != plan.mode.height {
                Log.error(.record, "wrong frame size", ["wanted": "\(plan.mode.width)x\(plan.mode.height)",
                                                        "got": "\(width)x\(height)"])
                throw RecordError.wrongFrameSize(wanted: "\(plan.mode.width)x\(plan.mode.height)", got: "\(width)x\(height)")
            }
        } catch {
            lock.withLock { failure = failure ?? RecordError(error) }
        }
        let (startedAt, failure) = lock.withLock { (self.startedAt, self.failure) }
        return TakeResult(plan: plan, startedAt: startedAt ?? Date(), durationSeconds: seconds, videoFrames: frames,
                          droppedFrames: dropped, failedAppends: 0, bytes: TakeRules.fileBytes(url), firstFrame: nil,
                          endReason: failure.map { "error: \($0.reason)" } ?? reason)
    }
}
