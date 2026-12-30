@preconcurrency import AVFoundation
import CamCore
import Foundation

/// The take that is running, or about to.
struct RunningTake {
    let plan: TakePlan
    let layout: CaptureLayout
    let recorder: any TakeRecording
    let isOnDrive: Bool
    let startedAt = ContinuousClock.now
    /// Passes the recorder's status on to the snapshot.
    var follower: Task<Void, Never>?
}

extension CaptureEngine {
    func startRecording(_ plan: TakePlan, to url: URL) async throws {
        await beginExclusive()
        defer { endExclusive() }
        guard take == nil else { throw CameraError.alreadyRecording }
        let now = state.value
        guard now.phase == .running, isConfigured, let layout = now.layout else { throw CameraError.notRunning }
        // The mode or lens may have changed while this waited for its turn.
        guard now.mode == .video(plan.mode), now.stop.lens == plan.stop.lens else { throw CameraError.modeChanged }
        guard !plan.mode.isTooHot(at: now.thermal) else { throw CameraError.tooHot }
        guard !plan.isTooHot(at: now.thermal) else { throw CameraError.tooHotForBakedLook }
        // A baked look is drawn from the Log 2 frames, and the movie file layout has none.
        guard !plan.bakesLook || (layout == .singleStream && plan.mode.canBakeLook) else {
            throw CameraError.bakedLookNeedsFrames
        }
        if plan.usesProStorage, [.unsupported, .notConfigured].contains(storage.state.status) {
            throw CameraError.storage(storage.state.status)
        }

        let recorder = try recorderFactory(plan, layout)
        take = RunningTake(plan: plan, layout: layout, recorder: recorder, isOnDrive: !TakeRules.isInsidePhone(url))
        state.update {
            $0.recording = .arming
            $0.endedTake = nil
        }
        do {
            if plan.mode.isRAW { try await lockWhiteBalance() }
            let setup = try recorderSetup(for: plan, layout: layout, url: url)
            videoOutput?.alwaysDiscardsLateVideoFrames = false
            // Before `start`, so the first frame after it isn't missed. An idle recorder ignores what it gets.
            // Steadied frames only count from the moment the recorder also takes sound.
            hub.setRecorder(recorder, recordsAudio: plan.recordsAudio, from: steadying == nil ? nil : .positiveInfinity)
            follow(recorder, of: plan.id)
            try await recorder.start(plan, to: url, setup: setup)
            if steadying != nil { hub.beginTake(at: frameClock.time) }
        } catch {
            Log.error(.camera, "take didn't start", ["layout": layout.rawValue, "error": "\(error)"])
            let blamesLayout = saysSomethingAboutLayout(error)
            clearTake()
            if blamesLayout { await fallBack(from: layout, plan: plan) }
            throw error
        }
    }

    func stopRecording(reason: String) async throws -> TakeResult {
        await beginExclusive()
        defer { endExclusive() }
        // The camera may have been quicker, because of a call or the heat.
        if take == nil, let ended = state.value.endedTake { return ended }
        return try await closeTake(reason: reason)
    }

    // MARK: Ending a take. The caller holds the exclusive turn.

    private func closeTake(reason: String) async throws -> TakeResult {
        guard let take else { throw CameraError.noTake }
        defer { clearTake() }
        state.update { $0.recording = .finishing }
        if !reason.hasPrefix("error") { await waitForSteadiedFrames() }
        // Sound keeps flowing until `stop` returns, so the last words aren't cut.
        let result = try await take.recorder.stop(reason: reason)
        if namedLayout == nil, result.durationSeconds >= 2, result.failedAppends == 0, !result.endReason.hasPrefix("error") {
            remember(take.layout, for: .video(take.plan.mode), works: true)
        }
        return result
    }

    /// The clock of the frames.
    private var frameClock: CMClock { session.synchronizationClock ?? CMClockGetHostTimeClock() }

    /// iOS looks ahead to steady a picture, so the last ones before the button arrive up to a second after it.
    private func waitForSteadiedFrames() async {
        guard steadying != nil, session.isRunning, !session.isInterrupted else { return }
        hub.endTake(at: frameClock.time)
        let deadline = ContinuousClock.now + .seconds(3)
        while !hub.hasPassedEnd, session.isRunning, !session.isInterrupted, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        if !hub.hasPassedEnd { Log.warning(.camera, "the last steadied frames didn't come") }
    }

    private func clearTake() {
        take?.follower?.cancel()
        take = nil
        hub.setRecorder(nil)
        videoOutput?.alwaysDiscardsLateVideoFrames = true
        releaseWhiteBalance()
        state.update { $0.recording = .idle }
    }

    /// For a take that nobody asked to stop. Its result waits in the snapshot.
    func endTake(reason: String) async {
        guard take != nil else { return }
        do {
            let result = try await closeTake(reason: reason)
            state.update { $0.endedTake = result }
        } catch {
            Log.error(.camera, "take not finished", ["reason": reason, "error": "\(error)"])
            say(error.localizedDescription)
        }
    }

    // MARK: Following the recorder

    private func follow(_ recorder: any TakeRecording, of id: UUID) {
        let statuses = recorder.statuses()
        take?.follower = Task { [weak self] in
            for await status in statuses { await self?.recorderChanged(to: status, take: id) }
        }
    }

    private func recorderChanged(to status: RecorderStatus, take id: UUID) {
        guard take?.plan.id == id else { return }
        switch status {
        case .failed(let message):
            // Handled in the event loop and not here: ending the take cancels the task this runs in.
            events.yield(.takeFailed(id, message))
        case .idle, .finishing:
            break       // the engine knows better when a take begins and ends
        case .arming, .recording:
            if state.value.recording != .finishing { state.update { $0.recording = status } }
        }
    }

    func takeFailed(_ id: UUID, message: String) async {
        await beginExclusive()
        defer { endExclusive() }
        guard let failed = take, failed.plan.id == id else { return }
        // The first steadied frame comes a second or two after the start.
        let isEarly = failed.startedAt.duration(to: .now) < .seconds(steadying == nil ? 2 : 5)
        let blamesLayout = isEarly && nothingElseIsWrong
        Log.error(.camera, "take failed", ["layout": failed.layout.rawValue, "early": isEarly, "error": message])
        // iOS closes a movie file by itself when a call comes in, and that may be heard of here first.
        await endTake(reason: session.isInterrupted ? "interrupted" : "error: \(message)")
        say(message)
        // The status is only a text, but the result names the cause.
        let unrelated = [RecordError.tooSlow, .storageRefused, .badSound, .diskFull].map { "error: \($0.reason)" }
        if blamesLayout, !unrelated.contains(state.value.endedTake?.endReason ?? "") { await fallBack(from: failed.layout, plan: failed.plan) }
    }

    /// Whether a failure can be the layout's fault. The recorder's own errors don't say, so the usual suspects are checked.
    private func saysSomethingAboutLayout(_ error: any Error) -> Bool {
        CameraError.isLayoutFault(error) && nothingElseIsWrong
    }

    private var nothingElseIsWrong: Bool {
        // An unplugged or slow drive fails in many ways, and none of them may switch a layout off for the phone too.
        guard take?.isOnDrive != true else { return false }
        guard session.isRunning, !session.isInterrupted, ![.critical, .shutdown].contains(state.value.thermal),
              (DeviceInfo.freeBytes() ?? .max) > 1_000_000_000 else { return false }
        guard take?.plan.usesProStorage == true else { return true }
        // `.busy` is normal while a take is running.
        let state = storage.state
        return [.ready, .busy].contains(state.status) && state.remainingBytes > 1_000_000_000
    }

    /// The take isn't started again by itself: the moment has passed, and the person should know that it failed.
    private func fallBack(from layout: CaptureLayout, plan: TakePlan) async {
        if steadying != nil, namedLayout == nil, let now = state.value.mode {
            // The layout may be fine without it.
            giveUpSteadiness(in: now, lens: plan.stop.lens, "Recording with stabilization failed, so it's off in this format. Try again.")
            isConfigured = false
            await bringUpWanted()
            return
        }
        // A layout named by the test bench is being tested. A baked look and our own Log have nothing to fall back to.
        guard namedLayout == nil, !plan.bakesLook, plan.mode.source != .ownLogOpenGate, let mode = state.value.mode else { return }
        remember(layout, for: mode, works: false)
        isConfigured = false
        await bringUpWanted()
        if state.value.phase == .running, state.value.layout != layout {
            say("Recording failed, so ProCam now records in another way. Try again.")
        }
    }

    // MARK: What the recorder needs from the camera

    /// `turn` nil: nobody looks at the screen, so gravity alone decides.
    func fileDegrees(_ turn: ScreenTurn?) -> Double {
        let level = rotation.map { Double($0.videoRotationAngleForHorizonLevelCapture) }
        return turn?.fileDegrees(level: level) ?? level ?? 0
    }

    private func recorderSetup(for plan: TakePlan, layout: CaptureLayout, url: URL) throws -> RecorderSetup {
        // Frozen here. A phone that is turned during a take doesn't turn the picture.
        let angle = fileDegrees(plan.turn)
        if let movieOutput {
            // This connection turns no pixels either. It only writes the angle into the file.
            if !plan.mode.isRAW, let connection = movieOutput.connection(with: .video),
               connection.isVideoRotationAngleSupported(CGFloat(angle)) {
                try ObjC.catching("videoRotationAngle") { connection.videoRotationAngle = CGFloat(angle) }
            }
            movieOutput.connection(with: .audio)?.isEnabled = plan.recordsAudio
            return RecorderSetup(videoSettings: [:], metadata: [], timeScale: 0, rotationDegrees: angle, movieOutput: movieOutput)
        }
        guard let videoOutput else { throw CameraError.notRunning }
        let codec = plan.mode.codec.avCodec
        var settings: [String: Any] = [:], metadata: [AVMetadataItem] = []
        // Our own Log is made from Bayer frames, for which iOS recommends nothing. `OwnLogFrames` has the settings.
        if plan.mode.source != .ownLogOpenGate {
            settings = try writerSettings(videoOutput, mode: plan.mode, url: url)
        }
        if plan.mode.isRAW {
            do {
                guard let recommended = try ObjC.catching("recommendedMovieMetadata", {
                    videoOutput.recommendedMovieMetadata(forVideoCodecType: codec, assetWriterOutputFileType: .mov)
                }) else { throw CameraError.layout("no metadata for \(codec.rawValue)") }
                metadata = recommended
            } catch {
                // Like the settings, iOS may keep this for drives. The frames carry color values too, and a take shows more
                // than none. The phone test says so when a file has no metadata.
                guard TakeRules.isInsidePhone(url) else { throw error }
                Log.warning(.camera, "RAW without its metadata", ["error": "\(error)"])
            }
        }
        return RecorderSetup(videoSettings: settings, metadata: metadata,
                             timeScale: plan.mode.rate.mediaTimeScale(recommended: videoOutput.recommendedMediaTimeScaleForAssetWriter),
                             rotationDegrees: angle, movieOutput: nil)
    }

    /// iOS's own settings where it has some. For ProRes RAW inside the phone it refuses to answer when it is told where the file
    /// goes, so it is asked without the place, and last the app names codec and size itself. HEVC in Log 2 isn't on its list either,
    /// although the encoder makes it: our own Log uses the same settings.
    private func writerSettings(_ output: AVCaptureVideoDataOutput, mode: VideoMode, url: URL) throws -> [String: Any] {
        let codec = mode.codec.avCodec
        let offered = output.availableVideoCodecTypesForAssetWriter(writingTo: .mov).contains(codec)
        if offered || mode.isRAW {
            let withPlace = try? ObjC.catching("recommendedVideoSettings with URL") {
                output.recommendedVideoSettings(forVideoCodecType: codec, assetWriterOutputFileType: .mov, outputFileURL: url)
            }
            if let settings = withPlace { return settings }
            let withoutPlace = try? ObjC.catching("recommendedVideoSettings") {
                output.recommendedVideoSettings(forVideoCodecType: codec, assetWriterOutputFileType: .mov)
            }
            if let settings = withoutPlace {
                Log.info(.camera, "writer settings without the file's place", ["codec": codec.rawValue])
                return settings
            }
        }
        guard mode.isRAW || mode.codec == .hevc10 else { throw CameraError.layout("no settings for \(codec.rawValue)") }
        Log.info(.camera, "writer settings made by the app", ["codec": codec.rawValue])
        return OwnLogFrames.videoSettings(for: mode)
    }
}
