@preconcurrency import AVFoundation
import CamCore
import Foundation

/// Connecting the camera, following the ten steps of *Configure the session* in the camera rules.
extension CaptureEngine {
    /// Tries the layouts of a mode until frames arrive. With `layout` set, only that one is tried and nothing is remembered.
    func bringUp(_ mode: CaptureMode, stop: FocalStop, layout named: CaptureLayout?) async throws {
        // Taking the outputs away would lose the photos that are still being made.
        await finishPhotos(within: .seconds(10))
        // Our own Log may be proven on one lens only. The test bench names a layout, and may try everything.
        if named == nil, let video = mode.video, !settings.value.ownLogOffer.allows(video, lens: stop.lens) { throw CameraError.noFormat }
        let candidates = named.map { [$0] } ?? LayoutChoice.candidates(for: mode, failed: failedLayouts(of: mode))
        guard !candidates.isEmpty else { throw CameraError.hidden }
        var last: (any Error)?
        for layout in candidates {
            // A stutter must not switch a layout off until the next iOS update, so it gets a second chance.
            for attempt in 1...(steadies(mode, lens: stop.lens, layout: layout) ? 3 : 2) {
                var isConfiguredAnew = false
                do {
                    // From the second try on it takes long enough to say something, and what was in the way may be gone.
                    if last != nil {
                        state.update { $0.phase = .starting }
                        try await Task.sleep(for: .milliseconds(400))
                    }
                    try configure(mode, stop: stop, layout: layout)
                    isConfiguredAnew = true
                    try await runSession()
                    checkSteadiness()
                    return
                } catch {
                    last = error
                    // `configure` cleans up after itself, and refuses some things before it touches a session that works.
                    if isConfiguredAnew {
                        isConfigured = false
                        acceptsControls = false
                    }
                    Log.error(.camera, "layout didn't start", ["layout": layout.rawValue, "mode": "\(mode)",
                                                               "attempt": attempt, "error": "\(error)"])
                    guard CameraError.isLayoutFault(error) else { throw error }
                    // Recording matters more, and the layout may be fine without it.
                    if isConfiguredAnew || !isConfigured, steadying != nil { giveUpSteadiness(in: mode, lens: stop.lens, "Stabilization doesn't work in this format, so it's off.") }
                }
            }
            if named == nil { remember(layout, for: mode, works: false) }
        }
        throw last ?? CameraError.hidden
    }

    /// Only with frames of our own, and never for the test bench, which names its layout.
    private func steadies(_ mode: CaptureMode, lens: Lens, layout: CaptureLayout) -> Bool {
        state.value.steadiness != .off && mode.canBeSteadied && layout == .singleStream && namedLayout == nil
            && !refusedSteadiness.contains(SteadyCase(mode: mode, lens: lens))
    }

    func giveUpSteadiness(in mode: CaptureMode, lens: Lens, _ text: String) {
        refusedSteadiness.insert(SteadyCase(mode: mode, lens: lens))
        say(text)
    }

    /// iOS may leave the picture as it is without a word.
    private func checkSteadiness() {
        guard steadying != nil else {
            state.update { $0.isSteadied = false }
            return
        }
        let active = videoOutput?.connection(with: .video)?.activeVideoStabilizationMode ?? .off
        let preview = previewOutput?.connection(with: .video)?.activeVideoStabilizationMode ?? .off
        Log.info(.camera, "stabilization", ["file": FormatCatalog.name(of: active), "screen": FormatCatalog.name(of: preview),
                                            "wanted": state.value.steadiness.rawValue])
        state.update { $0.isSteadied = active != .off }
    }

    func failedLayouts(of mode: CaptureMode) -> Set<CaptureLayout> {
        guard let video = mode.video else { return [] }
        return settings.value.layouts(for: video, iosBuild: DeviceInfo.layoutKey, thatWork: false)
    }

    func remember(_ layout: CaptureLayout, for mode: CaptureMode, works: Bool) {
        guard let video = mode.video else { return }
        let build = DeviceInfo.layoutKey
        guard !settings.value.layouts(for: video, iosBuild: build, thatWork: works).contains(layout) else { return }
        settings.update { $0.remember(layout, for: video, iosBuild: build, works: works) }
    }

    // MARK: Describing the lens

    func formatRecords(of lens: Lens, camera: AVCaptureDevice) -> [FormatRecord] {
        if let known = records[lens] { return known }
        let new = FormatCatalog.records(of: camera, lens: lens)
        records[lens] = new
        return new
    }

    func capabilities(of lens: Lens, camera: AVCaptureDevice, format: AVCaptureDevice.Format) -> LensCapabilities {
        let ownLog = settings.value.ownLogOffer
        var result = FormatCatalog.capabilities(of: lens, device: camera, format: format,
                                                records: formatRecords(of: lens, camera: camera)) {
            LayoutChoice.isHidden(.video($0), failed: failedLayouts(of: .video($0))) || !ownLog.allows($0, lens: lens)
        }
        if let missing = missingPhotoModes[lens] { result.photoModes.removeAll(where: missing.contains) }
        return result
    }

    func refreshCapabilities() {
        guard let device else { return }
        let new = capabilities(of: state.value.stop.lens, camera: device, format: device.activeFormat)
        state.update { $0.capabilities = new }
    }

    // MARK: Configuring

    /// No `await` in here: nothing may look at a session that is half set up.
    private func configure(_ mode: CaptureMode, stop: FocalStop, layout: CaptureLayout) throws {
        // Ask everything that can be asked before touching a session that works.
        guard let camera = FormatCatalog.device(for: stop.lens) else { throw CameraError.noLens(stop.lens) }
        guard let index = FormatChoice.index(for: mode, in: formatRecords(of: stop.lens, camera: camera)),
              camera.formats.indices.contains(index) else { throw CameraError.noFormat }
        let format = camera.formats[index]

        let offered = formatRecords(of: stop.lens, camera: camera)[index].stabilization
        let steadiness = steadies(mode, lens: stop.lens, layout: layout) ? state.value.steadiness : .off
        steadying = steadiness.recordingMode(offered: offered).flatMap(FormatCatalog.stabilizationMode).map {
            SteadyModes(recording: $0, preview: steadiness.previewMode(offered: offered).flatMap(FormatCatalog.stabilizationMode) ?? .off)
        }

        isConfigured = false
        acceptsControls = false
        stopObservingDevice()
        // Changing the format under a custom exposure has crashed other apps.
        try leaveCustomExposure(of: device)
        try leaveCustomExposure(of: camera)
        session.automaticallyConfiguresCaptureDeviceForWideColor = false

        try inConfiguration {
            try connect(camera, layout: layout, mode: mode)
            try setUp(camera, format: format, mode: mode, stop: stop)
            try setUpPhotoOutput(for: format, mode: mode)
            // The lists may be incomplete until the commit, so a miss here isn't final.
            _ = try choosePixelFormats(layout: layout, format: format, mode: mode)
            try settleConnections()
            configureButton(for: camera, format: format, mode: mode, stop: stop, layout: layout)
        }
        try inConfiguration {
            guard try choosePixelFormats(layout: layout, format: format, mode: mode) else {
                throw CameraError.layout("the output doesn't offer the format's own pixels")
            }
            if let video = mode.video { try chooseMovieCodec(for: video) }
            try settleConnections()
            try setUpPhotoOutput(for: format, mode: mode)       // ProRAW may only be offered now
        }
        if case .photo(let photo) = mode { try checkPhotoModes(wanted: photo, lens: stop.lens, format: format) }
        // Adding an input can reset them.
        try locked(camera) { try setFrameDurations(mode.rate, on: camera) }
        try checkCodec(for: mode, layout: layout, camera: camera)

        let cost = session.hardwareCost
        Log.info(.camera, "session set up", [
            "layout": layout.rawValue, "lens": stop.lens.rawValue, "cost": Double(cost), "format": index,
            "pixelFormat": FormatCatalog.fourCharacters(CMFormatDescriptionGetMediaSubType(format.formatDescription)),
            "colorSpace": camera.activeColorSpace.rawValue, "sound": audioOutput != nil || layout == .movieFile,
        ])
        guard cost <= 1 else { throw CameraError.layout("hardware cost \(cost)") }

        device = camera
        hub.setReadout(nil, lens: stop.lens)
        rotation = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: nil)
        refusedMixes = []
        let capabilities = capabilities(of: stop.lens, camera: camera, format: format)
        state.update {
            $0.mode = mode
            $0.stop = stop
            $0.layout = layout
            $0.capabilities = capabilities
            // The camera is back on auto until the requests are applied again.
            $0.exposure = ExposureRequest(biasEV: $0.exposure.biasEV)
            $0.exposureChange = nil
        }
        observeDevice(camera)
        isConfigured = true
    }

    /// Changes the session in one step. Every begin needs its commit, also after an error, or `startRunning` raises.
    func inConfiguration(_ body: () throws -> Void) throws {
        session.beginConfiguration()
        do {
            try body()
        } catch {
            _ = try? ObjC.catching("commitConfiguration") { session.commitConfiguration() }
            throw error
        }
        try ObjC.catching("commitConfiguration") { session.commitConfiguration() }
    }

    func locked<Result>(_ camera: AVCaptureDevice, _ body: () throws -> Result) throws -> Result {
        try camera.lockForConfiguration()
        defer { camera.unlockForConfiguration() }
        return try body()
    }

    private func leaveCustomExposure(of camera: AVCaptureDevice?) throws {
        guard let camera, camera.exposureMode == .custom, camera.isExposureModeSupported(.continuousAutoExposure) else { return }
        try locked(camera) {
            try ObjC.catching("exposureMode") { camera.exposureMode = .continuousAutoExposure }
        }
    }

    // MARK: Inputs and outputs

    private func connect(_ camera: AVCaptureDevice, layout: CaptureLayout, mode: CaptureMode) throws {
        for output in session.outputs { session.removeOutput(output) }
        for input in session.inputs { session.removeInput(input) }
        (videoInput, videoOutput, previewOutput, movieOutput, photoOutput, audioOutput) = (nil, nil, nil, nil, nil, nil)
        taps = []

        let input = try AVCaptureDeviceInput(device: camera)
        try add(input)
        videoInput = input
        if session.canSetSessionPreset(.inputPriority) {
            try ObjC.catching("sessionPreset") { session.sessionPreset = .inputPriority }
        }
        if mode.video != nil { addMicrophone(withOutput: layout != .movieFile) }

        switch layout {
        case .singleStream:
            // Steadied frames are up to a second old, so the screen can't use them.
            videoOutput = try addVideoOutput(kind: .log2YCbCr, isRecorded: true, isPreviewSized: false, isShown: steadying == nil)
            if steadying != nil { previewOutput = try addVideoOutput(kind: .log2YCbCr, isRecorded: false, isPreviewSized: true) }
        case .rawDual:
            videoOutput = try addVideoOutput(kind: .bayer12, isRecorded: true, isPreviewSized: false)
            previewOutput = try addVideoOutput(kind: .rawPreviewYCbCr, isRecorded: false, isPreviewSized: true)
        case .movieFile:
            let output = AVCaptureMovieFileOutput()
            try add(output)
            movieOutput = output
        case .photo:
            let output = AVCapturePhotoOutput()
            try add(output)
            photoOutput = output
            // Marked as recorded, because its frames are the proof that the camera runs.
            previewOutput = try addVideoOutput(kind: .photoPreview, isRecorded: true, isPreviewSized: true)
        }
        observePhotoOutput()
        if layout != .movieFile {
            // A preview layer may still be attached: the screen lets go of it only when it hears of the new layout.
            for connection in session.connections where connection.videoPreviewLayer != nil { session.removeConnection(connection) }
        }
    }

    private func add(_ input: AVCaptureDeviceInput) throws {
        guard session.canAddInput(input) else { throw CameraError.layout("input refused") }
        try ObjC.catching("addInput") { session.addInput(input) }
    }

    func add(_ output: AVCaptureOutput) throws {
        guard session.canAddOutput(output) else { throw CameraError.layout("\(type(of: output)) refused") }
        try ObjC.catching("addOutput") { session.addOutput(output) }
        // Otherwise iOS may set the output up after the start, and the first take stalls.
        if output.isDeferredStartSupported {
            try ObjC.catching("isDeferredStartEnabled") { output.isDeferredStartEnabled = false }
        }
    }

    func addVideoOutput(kind: FrameKind, isRecorded: Bool, isPreviewSized: Bool, isShown: Bool = true) throws -> AVCaptureVideoDataOutput {
        let output = AVCaptureVideoDataOutput()
        let tap = FrameTap(hub: hub, kind: kind, isRecorded: isRecorded, isShown: isShown)
        output.setSampleBufferDelegate(tap, queue: mediaQueue)
        output.alwaysDiscardsLateVideoFrames = true         // off during a take
        try add(output)
        // In this order: while the first is on, the second can't be set, and iOS may shrink the frames by itself.
        try ObjC.catching("automaticallyConfiguresOutputBufferDimensions") {
            output.automaticallyConfiguresOutputBufferDimensions = false
        }
        try ObjC.catching("deliversPreviewSizedOutputBuffers") { output.deliversPreviewSizedOutputBuffers = isPreviewSized }
        taps.append(tap)
        return output
    }

    /// A phone without a free microphone still films. `withOutput` false: the movie output takes the sound itself.
    private func addMicrophone(withOutput: Bool) {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let microphone = AVCaptureDevice.default(for: .audio) else { return }
        do {
            try add(AVCaptureDeviceInput(device: microphone))
            if withOutput {
                let output = AVCaptureAudioDataOutput()
                let tap = AudioTap(hub: hub)
                output.setSampleBufferDelegate(tap, queue: mediaQueue)
                try add(output)
                taps.append(tap)
                audioOutput = output
            }
            // Without this, iOS mutes the record button's tap while the microphone is on.
            try AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(true)
        } catch {
            Log.error(.camera, "microphone not fully set up", ["error": "\(error)"])
        }
    }

    /// The picture is never rotated: RAW can't be, and the angle goes into the file as a note.
    private func settleConnections() throws {
        for connection in session.connections where connection.videoPreviewLayer == nil {
            if connection.isVideoStabilizationSupported {
                let mode: AVCaptureVideoStabilizationMode = switch connection.output {
                case .some(let output) where output === videoOutput: steadying?.recording ?? .off
                case .some(let output) where output === previewOutput: steadying?.preview ?? .off
                default: .off
                }
                try ObjC.catching("preferredVideoStabilizationMode") { connection.preferredVideoStabilizationMode = mode }
            }
            if connection.isVideoRotationAngleSupported(0) { connection.videoRotationAngle = 0 }
        }
    }

    // MARK: The device

    private func setUp(_ camera: AVCaptureDevice, format: AVCaptureDevice.Format, mode: CaptureMode, stop: FocalStop) throws {
        try locked(camera) {
            try ObjC.catching("activeFormat") { camera.activeFormat = format }
            let space: AVCaptureColorSpace? = switch mode {
            case .video(let video): video.usesAppleLog ? .appleLog2 : nil       // RAW keeps the format's own
            case .photo: .P3_D65
            }
            if let space {
                guard format.supportedColorSpaces.contains(space) else { throw CameraError.noFormat }
                try ObjC.catching("activeColorSpace") { camera.activeColorSpace = space }
            }
            if format.isAutoVideoFrameRateSupported, camera.isAutoVideoFrameRateEnabled {
                try ObjC.catching("isAutoVideoFrameRateEnabled") { camera.isAutoVideoFrameRateEnabled = false }
            }
            try setFrameDurations(mode.rate, on: camera)
        }
        try setZoom(stop, on: camera)
    }

    /// Both the same, so the rate can't drift. The recorders rely on it to find missing frames.
    func setFrameDurations(_ rate: FrameRate, on camera: AVCaptureDevice) throws {
        try ObjC.catching("activeVideoMinFrameDuration") { camera.activeVideoMinFrameDuration = rate.frameDuration }
        try ObjC.catching("activeVideoMaxFrameDuration") { camera.activeVideoMaxFrameDuration = rate.frameDuration }
    }

    func setZoom(_ stop: FocalStop, on camera: AVCaptureDevice) throws {
        let factor = CGFloat(stop.zoomFactor)
        guard factor <= camera.activeFormat.videoMaxZoomFactor else { throw CameraError.notOffered(stop) }
        try locked(camera) {
            try ObjC.catching("videoZoomFactor") { camera.videoZoomFactor = factor }
        }
    }

    // MARK: Pixels and codecs

    /// The recording output delivers exactly what the sensor format holds, or half of its color rows for HEVC, which
    /// takes no more. False when it isn't offered, or not yet.
    private func choosePixelFormats(layout: CaptureLayout, format: AVCaptureDevice.Format, mode: CaptureMode) throws -> Bool {
        var isComplete = true
        if let videoOutput {
            let own = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            let isHEVC = mode.video.map { $0.usesAppleLog && $0.codec == .hevc10 } ?? false
            isComplete = try setPixelFormat((isHEVC ? [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange] : []) + [own], on: videoOutput)
        }
        if let previewOutput {
            // Photo mode shows Apple's 8-bit picture.
            let eightBit = [kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            isComplete = try setPixelFormat((layout == .photo ? eightBit : []) + [
                kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            ], on: previewOutput) && isComplete
        }
        return isComplete
    }

    /// Takes the first of `wanted` that is offered.
    func setPixelFormat(_ wanted: [OSType], on output: AVCaptureVideoDataOutput) throws -> Bool {
        let offered = output.availableVideoPixelFormatTypes
        guard let type = wanted.first(where: offered.contains) else {
            Log.warning(.camera, "pixel format not offered", [
                "wanted": wanted.map(FormatCatalog.fourCharacters).joined(separator: " "),
                "offered": offered.map(FormatCatalog.fourCharacters).joined(separator: " "),
            ])
            return false
        }
        // The key for the size only repeats what `deliversPreviewSizedOutputBuffers` says, so it is left out.
        try ObjC.catching("videoSettings") {
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: type]
        }
        return true
    }

    /// Set here as well as by the recorder, so the camera pipeline is ready for ProRes before the first take.
    private func chooseMovieCodec(for mode: VideoMode) throws {
        guard let movieOutput, let connection = movieOutput.connection(with: .video) else { return }
        let codec = mode.codec.avCodec
        guard movieOutput.availableVideoCodecTypes.contains(codec) else { return }      // `checkCodec` looks again
        try ObjC.catching("setOutputSettings") { movieOutput.setOutputSettings([AVVideoCodecKey: codec.rawValue], for: connection) }
    }

    /// ProRes is sometimes missing from the list until one more empty configuration.
    private func checkCodec(for mode: CaptureMode, layout: CaptureLayout, camera: AVCaptureDevice) throws {
        // Our own Log is encoded from pictures the app makes, so the output has no say in it.
        guard let video = mode.video, video.source != .ownLogOpenGate else { return }
        // The writer path encodes HEVC with the app's own settings when iOS has none, see `writerSettings`.
        if video.codec == .hevc10, layout == .singleStream { return }
        let codec = video.codec.avCodec
        func offered() -> [AVVideoCodecType] {
            videoOutput?.availableVideoCodecTypesForAssetWriter(writingTo: .mov) ?? movieOutput?.availableVideoCodecTypes ?? []
        }
        if offered().contains(codec) { return }
        try inConfiguration {}
        guard offered().contains(codec) else {
            Log.error(.camera, "codec not offered", ["wanted": codec.rawValue, "layout": layout.rawValue,
                                                     "offered": offered().map(\.rawValue).joined(separator: " ")])
            throw CameraError.layout("codec \(codec.rawValue) not offered")
        }
        try inConfiguration { try chooseMovieCodec(for: video) }
        try locked(camera) { try setFrameDurations(video.rate, on: camera) }
    }

    // MARK: Running

    /// Returns once pictures arrive. Some setups are accepted and then never deliver a frame.
    func runSession() async throws {
        hub.resetCounts()
        if !session.isRunning { try ObjC.catching("startRunning") { session.startRunning() } }
        let deadline = ContinuousClock.now + .seconds(steadying == nil ? 3 : 6)
        while !isDelivering {
            if session.isInterrupted { throw CameraError.interrupted }
            guard ContinuousClock.now < deadline else { throw CameraError.layout("no frames in time") }
            try await Task.sleep(for: .milliseconds(20))
        }
        applyWantedControls()
        publishPhotoReadiness()         // in case iOS didn't announce the change
    }

    /// The movie file layout delivers no frames, so its connection has to do as proof.
    private var isDelivering: Bool {
        guard session.isRunning, !session.isInterrupted else { return false }
        if let movieOutput { return movieOutput.connection(with: .video)?.isActive ?? false }
        return hub.counts.frames > 0
    }
}

extension FrameRate {
    var frameDuration: CMTime { CMTime(value: CMTimeValue(seconds), timescale: frames) }
}
