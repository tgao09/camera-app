@preconcurrency import AVFoundation
import CamCore
import Foundation
import Synchronization

/// Runs the camera. Everything here happens on one serial queue, which is also the actor's executor.
///
/// Its other parts: `+Session` connects the outputs, `+Controls` sets exposure, focus and white balance,
/// `+Recording` runs takes, `+Health` reacts to heat, calls and errors, and `PhotoCapture` takes photos. Session, device and outputs are internal,
/// because WP-26 extends the actor from its own file.
actor CaptureEngine: CameraControlling {
    let queue = DispatchSerialQueue(label: "procam.camera", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
    /// Frames and sound arrive here, never on the actor's queue.
    let mediaQueue = DispatchQueue(label: "procam.media", qos: .userInteractive)

    let session = AVCaptureSession()
    let settings: SettingsStore
    let storage: any ProStorageProviding
    let recorderFactory: RecorderFactory
    let hub = FrameHub()
    let state: Broadcaster<CameraSnapshot>
    nonisolated let previewSource: any CameraPreviewSource
    let controlPanel: CameraControlPanel            // WP-26

    // MARK: What is connected now. Filled by `configure`.

    var device: AVCaptureDevice?
    var videoInput: AVCaptureDeviceInput?
    var videoOutput: AVCaptureVideoDataOutput?      // the one that records
    var previewOutput: AVCaptureVideoDataOutput?    // rawDual and photo
    var movieOutput: AVCaptureMovieFileOutput?
    var photoOutput: AVCapturePhotoOutput?
    var audioOutput: AVCaptureAudioDataOutput?
    /// The outputs hold their delegates weakly.
    var taps: [NSObject] = []
    var rotation: AVCaptureDevice.RotationCoordinator?
    var records: [Lens: [FormatRecord]] = [:]
    var isConfigured = false

    // MARK: What was asked for

    var wantsRunning = false
    var hasChosenMode = false
    /// The layout somebody named in `apply`. nil = the engine chooses.
    var namedLayout: CaptureLayout?
    var wantedExposure = ExposureRequest()
    var wantedFocus = FocusRequest.continuous
    var wantedWhiteBalance = WhiteBalanceRequest.auto

    // MARK: Stabilization. What was asked for is `CameraSnapshot.steadiness`.

    struct SteadyModes {
        var recording: AVCaptureVideoStabilizationMode
        var preview: AVCaptureVideoStabilizationMode
    }
    /// What the session is set up for. nil = the frames come as the sensor saw them, and at once.
    var steadying: SteadyModes?
    /// What didn't run or record with stabilization. Forgotten when it is set again.
    struct SteadyCase: Hashable {
        var mode: CaptureMode
        var lens: Lens
    }
    var refusedSteadiness: Set<SteadyCase> = []

    // MARK: Controls

    /// False while the session is being set up. Requests are then kept and applied afterwards.
    var acceptsControls = false
    var exposureGate = NewestOnly<ExposureRequest>()
    var focusGate = NewestOnly<FocusRequest>()
    var whiteBalanceGate = NewestOnly<WhiteBalanceRequest>()
    /// Mixes that raised an exception although iOS had said yes to them. Forgotten with the next format.
    var refusedMixes: Set<ExposureMix> = []
    var holdsWhiteBalance = false
    var deviceObservers: [NSKeyValueObservation] = []
    let isReadoutPending = Mutex(false)

    // MARK: Photos

    /// The photos on their way, by the ID of their settings. The output holds its delegates weakly or not at all.
    var shots: [Int64: PhotoProcessor] = [:]
    var photoObserver: NSKeyValueObservation?
    /// Photo modes a lens has a format for, and which its photo output then didn't offer. Found out while connecting.
    var missingPhotoModes: [Lens: Set<PhotoMode>] = [:]

    // MARK: Takes and health

    var take: RunningTake?
    let events: AsyncStream<CameraEvent>.Continuation
    private var eventStream: AsyncStream<CameraEvent>?
    var notificationTokens: [any NSObjectProtocol] = []
    var restarts: [ContinuousClock.Instant] = []

    init(settings: SettingsStore, storage: any ProStorageProviding, recorderFactory: @escaping RecorderFactory) {
        self.settings = settings
        self.storage = storage
        self.recorderFactory = recorderFactory
        previewSource = SessionPreview(session: session)
        controlPanel = CameraControlPanel(queue: queue)
        var snapshot = CameraSnapshot()
        let source = settings.value.defaultVideoSource
        // Only 4K comes as HEVC, which is what fits outside the fast space.
        let chosen = source == .log2 || source == .log2OpenGate ? settings.value.defaultVideoCodec : nil
        let codec: VideoCodec? = settings.value.recordPlace == .phone && source == .log2 ? .hevc10 : chosen?.usesProStorage == false ? nil : chosen
        snapshot.mode = .video(FormatChoice.standardMode(source, rate: settings.value.defaultFrameRate, codec: codec))
        snapshot.steadiness = settings.value.steadiness
        state = Broadcaster(snapshot)
        (eventStream, events) = AsyncStream.makeStream(of: CameraEvent.self)
    }

    func snapshots() -> AsyncStream<CameraSnapshot> { state.stream() }

    func setConsumers(_ consumers: [any FrameConsumer]) { hub.setConsumers(consumers) }

    // MARK: One thing at a time

    private var isBusy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// An actor lets other calls in at every `await`. Starting, stopping, switching and recording must not overlap,
    /// so they line up here. Always pair it with `endExclusive`.
    func beginExclusive() async {
        guard isBusy else {
            isBusy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func endExclusive() {
        if waiting.isEmpty { isBusy = false } else { waiting.removeFirst().resume() }
    }

    // MARK: Start and stop

    func start() async {
        await beginExclusive()
        defer { endExclusive() }
        wantsRunning = true
        if state.value.phase == .running, session.isRunning { return }
        do {
            try findCamera()
        } catch {
            fail(error)
            return
        }
        guard await hasPermission() else {
            state.update { $0.phase = .needsPermission }
            return
        }
        followEvents()
        await bringUpWanted()
    }

    func stop() async {
        let time = await BackgroundTime.begin("Stop camera")
        await beginExclusive()
        wantsRunning = false
        await endTake(reason: "interrupted")
        await finishPhotos(within: .seconds(10))
        acceptsControls = false
        if session.isRunning { session.stopRunning() }
        state.update { $0.phase = .idle }
        endExclusive()
        await time.end()
    }

    /// Describes the lens before anything else is tried, because a screen without `capabilities` says that this phone
    /// can't run the app at all. Picks the mode for the first start.
    private func findCamera() throws {
        let lens = state.value.stop.lens
        guard let camera = FormatCatalog.device(for: lens) else {
            throw lens == .wide24 ? CameraError.unsupportedPhone : CameraError.noLens(lens)
        }
        guard state.value.capabilities == nil else { return }
        let capabilities = capabilities(of: lens, camera: camera, format: camera.activeFormat)
        state.update { $0.capabilities = capabilities }
        guard !hasChosenMode, let wanted = state.value.mode?.video else { return }
        guard let nearest = FormatChoice.nearest(to: wanted, in: capabilities.videoModes) else { throw CameraError.noFormat }
        hasChosenMode = true
        state.update { $0.mode = .video(nearest) }
    }

    /// Without the microphone the app still works and records silent takes.
    private func hasPermission() async -> Bool {
        for type in [AVMediaType.video, .audio] where AVCaptureDevice.authorizationStatus(for: type) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: type)
        }
        return AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    }

    /// Runs what the snapshot says, and says in the snapshot how that went.
    func bringUpWanted() async {
        guard let mode = state.value.mode else { return }
        state.update { $0.phase = .starting }
        do {
            if isConfigured {
                do {
                    try await runSession()
                } catch where CameraError.isLayoutFault(error) {
                    Log.warning(.camera, "setting the session up again", ["error": "\(error)"])
                    isConfigured = false
                }
            }
            if !isConfigured { try await bringUp(mode, stop: state.value.stop, layout: namedLayout) }
            state.update { $0.phase = .running }
        } catch {
            fail(error)
        }
    }

    func fail(_ error: any Error) {
        Log.error(.camera, "camera not running", ["error": "\(error)"])
        acceptsControls = false
        let isPause = error as? CameraError == .interrupted
        state.update {
            // The reason may already be there, from iOS itself.
            if isPause, case .interrupted = $0.phase { return }
            $0.phase = isPause ? .interrupted(error.localizedDescription) : .failed(error.localizedDescription)
        }
    }

    // MARK: Mode and lens

    func apply(_ mode: CaptureMode, layout: CaptureLayout?) async throws {
        await beginExclusive()
        defer { endExclusive() }
        guard take == nil else { throw CameraError.takeRunning("mode") }
        let now = state.value
        if layout == nil, namedLayout == nil, mode == now.mode, now.phase == .running { return }
        let stop = mode.allowsCropStops ? now.stop : now.stop.lens.baseStop
        try await change(to: mode, stop: stop, layout: layout)
    }

    func select(_ stop: FocalStop) async throws {
        await beginExclusive()
        defer { endExclusive() }
        let now = state.value
        guard let mode = now.mode, stop != now.stop else { return }
        guard stop.zoomFactor == 1 || mode.allowsCropStops else { throw CameraError.notOffered(stop) }
        if stop.lens == now.stop.lens {
            if isConfigured, let device { try setZoom(stop, on: device) }
            state.update { $0.stop = stop }
            return
        }
        guard take == nil else { throw CameraError.takeRunning("lens") }
        try await change(to: mode, stop: stop, layout: namedLayout)
    }

    /// Sets the session up again, because steadied frames come late and the screen then needs frames of its own.
    func set(steadiness: Steadiness) async throws {
        await beginExclusive()
        defer { endExclusive() }
        guard take == nil else { throw CameraError.takeRunning("stabilization") }
        let now = state.value
        guard steadiness != now.steadiness || !refusedSteadiness.isEmpty else { return }
        refusedSteadiness = []
        state.update { $0.steadiness = steadiness }
        guard now.mode?.canBeSteadied == true, namedLayout == nil else { return }
        isConfigured = false
        if wantsRunning, now.phase == .running { await bringUpWanted() }
    }

    /// If the new setup doesn't work, the old one comes back and the caller gets the error.
    private func change(to mode: CaptureMode, stop: FocalStop, layout: CaptureLayout?) async throws {
        let old = state.value
        let oldExposure = wantedExposure, oldFocus = wantedFocus, oldWhiteBalance = wantedWhiteBalance, oldLayout = namedLayout
        hasChosenMode = true
        namedLayout = layout
        if let from = old.mode?.rate, mode.video != nil, old.mode?.video != nil {
            wantedExposure = ExposureLogic.changingFrameRate(wantedExposure, from: from, to: mode.rate)
        }
        if stop.lens != old.stop.lens {
            // A focus position or a point belongs to one lens. A white balance held "as it is" goes along as a number.
            wantedFocus = .continuous
            if wantedWhiteBalance == .lockCurrent, let readout = old.readout {
                wantedWhiteBalance = .manual(kelvin: readout.kelvin, tint: readout.tint)
            }
        }
        let newExposure = wantedExposure, newFocus = wantedFocus, newWhiteBalance = wantedWhiteBalance
        guard wantsRunning, old.phase == .running else {
            isConfigured = false
            state.update {
                $0.mode = mode
                $0.stop = stop
                // Otherwise the next start would describe the old lens.
                if stop.lens != old.stop.lens { $0.capabilities = nil }
            }
            if stop.lens != old.stop.lens { try? findCamera() }
            // "Try again" on the screen isn't the only way out of a failure: another mode may work.
            if wantsRunning, case .failed = old.phase { await bringUpWanted() }
            return
        }
        do {
            if try await !switchPhotoMode(to: mode, stop: stop, layout: layout) {
                try await bringUp(mode, stop: stop, layout: layout)
            }
            state.update { $0.phase = .running }
        } catch CameraError.interrupted {
            state.update {
                $0.mode = mode
                $0.stop = stop
            }
            fail(CameraError.interrupted)
        } catch {
            // Unless somebody asked for something else meanwhile.
            if wantedExposure == newExposure { wantedExposure = oldExposure }
            if wantedFocus == newFocus { wantedFocus = oldFocus }
            if wantedWhiteBalance == newWhiteBalance { wantedWhiteBalance = oldWhiteBalance }
            namedLayout = oldLayout
            state.update {
                $0.mode = old.mode
                $0.stop = old.stop
            }
            if !isConfigured || !session.isRunning || !acceptsControls { await bringUpWanted() }
            refreshCapabilities()       // a mode that just failed may be hidden now
            throw error
        }
    }

    // MARK: Facts

    func diagnostics() async -> CameraDiagnostics {
        for lens in Lens.allCases {
            if let camera = FormatCatalog.device(for: lens) { _ = formatRecords(of: lens, camera: camera) }
        }
        let counts = hub.counts
        let codecs = videoOutput?.availableVideoCodecTypesForAssetWriter(writingTo: .mov)
            ?? movieOutput?.availableVideoCodecTypes ?? []
        let pixelFormats = (videoOutput ?? previewOutput)?.availableVideoPixelFormatTypes ?? []
        return CameraDiagnostics(layout: state.value.layout?.rawValue ?? "none", hardwareCost: Double(session.hardwareCost),
                                 videoCodecs: codecs.map(\.rawValue),
                                 outputPixelFormats: pixelFormats.map(FormatCatalog.fourCharacters),
                                 droppedFrames: counts.dropped, framesCarryExif: counts.frameCarriesExif,
                                 formats: Lens.allCases.flatMap { records[$0] ?? [] })
    }

    // MARK: Events

    /// Heat, calls and errors arrive on any thread. One loop handles them in order.
    private func followEvents() {
        guard let stream = eventStream else { return }
        eventStream = nil
        observeSession()
        Task { [weak self] in
            for await event in stream { await self?.handle(event) }
        }
    }
}
