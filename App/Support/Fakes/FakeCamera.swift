import AVFoundation
import CamCore
import CoreImage
import Foundation

struct FakeCameraError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// A camera for the Simulator and for tests. It accepts every request a real one would, and sends the frames
/// described in `FakePattern`. They are 1920 x 1080 whatever the mode says.
actor FakeCamera: CameraControlling {
    static let log2Mode = VideoMode(source: .log2, width: 3840, height: 2160, rate: .fps24, codec: .proRes422LT)

    private struct NoPreviewLayer: CameraPreviewSource {
        func attach(to layer: AVCaptureVideoPreviewLayer) {}
        func detach(from layer: AVCaptureVideoPreviewLayer) {}
    }

    nonisolated let previewSource: any CameraPreviewSource = NoPreviewLayer()
    private let state: Broadcaster<CameraSnapshot>
    private let source: FakeFrameSource
    private let recorderFactory: RecorderFactory
    private let supportsExposure: @Sendable (ExposureRequest) -> Bool
    private var recorder: (any TakeRecording)?
    private var follower: Task<Void, Never>?
    private var photoStep: (@Sendable (CapturedPhoto) async throws -> CapturedPhoto)?

    /// `supportsExposure` stands in for a phone that refuses some mixes of auto and manual.
    init(recorderFactory: @escaping RecorderFactory = { _, _ in FakeRecorder() },
         supportsExposure: @escaping @Sendable (ExposureRequest) -> Bool = { _ in true }) {
        self.recorderFactory = recorderFactory
        self.supportsExposure = supportsExposure
        let readout = Self.automaticReadout(for: Self.capabilities(of: .wide24))
        var snapshot = CameraSnapshot()
        snapshot.mode = .video(Self.log2Mode)
        snapshot.layout = .singleStream
        snapshot.capabilities = Self.capabilities(of: .wide24)
        snapshot.readout = readout
        state = Broadcaster(snapshot)
        source = FakeFrameSource(readout: readout)
    }

    /// For screenshots and tests of states such as no permission, too hot or interrupted.
    nonisolated func simulate(_ change: (inout CameraSnapshot) -> Void) { state.update(change) }

    func snapshots() -> AsyncStream<CameraSnapshot> { state.stream() }

    func start() {
        state.update { $0.phase = .running }
        source.start()
    }

    func stop() async {
        await endTake(reason: "interrupted")
        source.stop()
        state.update { $0.phase = .idle }
    }

    func apply(_ mode: CaptureMode, layout: CaptureLayout?) throws {
        guard recorder == nil else { throw FakeCameraError("The mode can't change during a take.") }
        let chosen = layout ?? Self.usualLayout(for: mode)
        source.setKind(Self.frameKind(for: chosen))
        state.update {
            $0.mode = mode
            $0.layout = chosen
            $0.isSteadied = $0.steadiness != .off && mode.canBeSteadied
            if case .photo = mode { $0.photoReadiness = .ready } else { $0.photoReadiness = .off }
            if !mode.allowsCropStops { $0.stop = $0.stop.lens.baseStop }
        }
        set(exposure: state.value.exposure)
    }

    func set(steadiness: Steadiness) throws {
        guard recorder == nil else { throw FakeCameraError("The stabilization can't change during a take.") }
        state.update {
            $0.steadiness = steadiness
            $0.isSteadied = steadiness != .off && $0.mode?.canBeSteadied == true
        }
    }

    func select(_ stop: FocalStop) throws {
        let now = state.value
        if let mode = now.mode, !mode.allowsCropStops, stop.zoomFactor != 1 {
            throw FakeCameraError("\(stop.rawValue) mm isn't available in \(mode.isPhoto ? "12 RAW" : "open gate").")
        }
        if recorder != nil, stop.lens != now.stop.lens {
            throw FakeCameraError("The lens can't change during a take.")
        }
        state.update {
            $0.stop = stop
            $0.capabilities = Self.capabilities(of: stop.lens)
        }
        set(exposure: now.exposure)
    }

    func set(exposure wanted: ExposureRequest) {
        let snapshot = state.value
        guard let capabilities = snapshot.capabilities, let readout = snapshot.readout else { return }
        let clamped = Self.clamp(wanted, to: capabilities, mode: snapshot.mode)
        let resolution = resolveExposure(clamped, readout: readout, lastAccepted: snapshot.exposure,
                                         supports: supportsExposure)
        let auto = Self.automaticReadout(for: capabilities)
        let new = state.update {
            $0.exposure = resolution.request
            $0.requestedExposure = wanted
            $0.exposureChange = resolution.request == clamped && !resolution.wasRefused ? nil : resolution
            $0.readout?.aperture = resolution.request.aperture.manualValue ?? auto.aperture
            $0.readout?.shutterSeconds = resolution.request.shutterSeconds.manualValue ?? auto.shutterSeconds
            $0.readout?.iso = resolution.request.iso.manualValue ?? auto.iso
        }
        if let readout = new.readout { source.set(readout: readout, lens: new.stop.lens) }
    }

    func set(focus: FocusRequest) {
        state.update {
            $0.focus = focus
            switch focus {
            case .continuous, .point: $0.readout?.lensPosition = 0.7
            case .manual(let position): $0.readout?.lensPosition = min(max(position, 0), 1)
            }
        }
    }

    func set(whiteBalance: WhiteBalanceRequest) {
        state.update {
            $0.whiteBalance = whiteBalance
            switch whiteBalance {
            case .auto:
                $0.readout?.kelvin = 5600
                $0.readout?.tint = 0
            case .lockCurrent:
                break
            case .manual(let kelvin, let tint):
                $0.readout?.kelvin = min(max(kelvin, 2500), 10_000)
                $0.readout?.tint = min(max(tint, -150), 150)
            }
        }
    }

    func setConsumers(_ consumers: [any FrameConsumer]) { source.setConsumers(consumers) }

    func startRecording(_ plan: TakePlan, to url: URL) async throws {
        guard recorder == nil else { throw FakeCameraError("A take is already running.") }
        let snapshot = state.value
        guard snapshot.phase == .running else { throw FakeCameraError("The camera isn't running.") }
        let new = try recorderFactory(plan, snapshot.layout ?? .singleStream)
        recorder = new      // before the wait, so a second start is refused
        state.update {
            $0.recording = .arming
            $0.endedTake = nil
        }
        let statuses = new.statuses()
        follower = Task { [weak self] in
            for await status in statuses { await self?.recorderChanged(to: status) }
        }
        do {
            try await new.start(plan, to: url, setup: RecorderSetup(videoSettings: [:], metadata: [], timeScale: 24_000,
                                                                    rotationDegrees: 0, movieOutput: nil))
        } catch {
            forgetTake()
            throw error
        }
        source.setRecorder(new)
    }

    func stopRecording(reason: String) async throws -> TakeResult {
        guard let recorder else {
            if let ended = state.value.endedTake { return ended }
            throw FakeCameraError("No take is running.")
        }
        source.setRecorder(nil)
        defer { forgetTake() }
        return try await recorder.stop(reason: reason)
    }

    /// Ends the take the way heat, a call or an error do on a real phone.
    func endTake(reason: String) async {
        guard recorder != nil, let result = try? await stopRecording(reason: reason) else { return }
        state.update { $0.endedTake = result }
    }

    /// The take is gone and nobody gets a result, as when the camera can't close it.
    func loseTake() {
        source.setRecorder(nil)
        forgetTake()
    }

    private func recorderChanged(to status: RecorderStatus) {
        if recorder != nil, status != .idle { state.update { $0.recording = status } }
    }

    private func forgetTake() {
        follower?.cancel()
        recorder = nil
        state.update { $0.recording = .idle }
    }

    /// A JPEG of the test picture, whatever the mode. It isn't a RAW file.
    func capturePhoto(_ mode: PhotoMode, turn: ScreenTurn?) async throws -> CapturedPhoto {
        guard state.value.mode == .photo(mode) else { throw CameraError.modeChanged }
        let photo = try testPhoto(mode)
        return try await photoStep?(photo) ?? photo
    }

    /// Runs before a photo is handed out: to make it wait, fail or come out differently.
    func setPhotoStep(_ step: (@Sendable (CapturedPhoto) async throws -> CapturedPhoto)?) { photoStep = step }

    private func testPhoto(_ mode: PhotoMode) throws -> CapturedPhoto {
        guard let frame = source.currentFrame(), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let data = CIContext().jpegRepresentation(of: CIImage(cvPixelBuffer: frame.pixelBuffer),
                                                        colorSpace: space) else {
            throw FakeCameraError("The test photo couldn't be made.")
        }
        let now = state.value
        return CapturedPhoto(fileData: data, mode: mode, info: frame.info, requested: now.exposure,
                             wasExposureChanged: false, takenAt: .now, stop: now.stop,
                             whiteBalance: .init(request: now.whiteBalance, kelvin: now.readout?.kelvin ?? 5600,
                                                 tint: now.readout?.tint ?? 0),
                             width: CVPixelBufferGetWidth(frame.pixelBuffer), height: CVPixelBufferGetHeight(frame.pixelBuffer))
    }

    func diagnostics() -> CameraDiagnostics {
        CameraDiagnostics(layout: state.value.layout?.rawValue ?? "none", hardwareCost: 0, videoCodecs: [],
                          outputPixelFormats: ["x420"], droppedFrames: 0, framesCarryExif: false, formats: [])
    }

    // MARK: What the fake phone can do

    static func capabilities(of lens: Lens) -> LensCapabilities {
        let stops: [Double] = switch lens {
        case .ultraWide13: [2.2]
        case .wide24: [1.48, 1.8, 2.8, 4]
        case .tele100: [2.8]
        }
        let rates = [FrameRate.fps24, FrameRate(frames: 25), FrameRate(frames: 30),
                     FrameRate(frames: 24_000, seconds: 1001), FrameRate(frames: 30_000, seconds: 1001)]
        let shapes: [(VideoMode.Source, Int, Int, VideoCodec)] = [
            (.log2, 3840, 2160, .proRes422LT), (.log2, 3840, 2160, .hevc10),
            (.log2OpenGate, 1920, 1440, .proRes422LT), (.rawOpenGate, 4224, 3024, .proResRAW),
        ]
        return LensCapabilities(
            lens: lens, apertureStops: stops, apertureRange: stops[0]...stops[stops.count - 1],
            isoRange: 55...5280, shutterRange: 1.0 / 50_000...1, maxZoomBeforeUpscale: 2, supportsManualFocus: true,
            videoModes: shapes.flatMap { shape in
                rates.map { VideoMode(source: shape.0, width: shape.1, height: shape.2, rate: $0, codec: shape.3) }
            },
            photoModes: PhotoMode.allCases,
            driveModes: FormatChoice.driveRates.map { FormatChoice.standardMode(.log2, rate: $0) })
    }

    private static func automaticReadout(for capabilities: LensCapabilities) -> CameraReadout {
        CameraReadout(aperture: capabilities.apertureRange.lowerBound, shutterSeconds: 1.0 / 48, iso: 100,
                      lensPosition: 0.7, kelvin: 5600, tint: 0, meterOffsetEV: 0, isFocusing: false)
    }

    private static func clamp(_ wanted: ExposureRequest, to capabilities: LensCapabilities,
                              mode: CaptureMode?) -> ExposureRequest {
        func limit(_ setting: Setting<Double>, _ range: ClosedRange<Double>) -> Setting<Double> {
            guard let value = setting.manualValue else { return .auto }
            return .manual(min(max(value, range.lowerBound), range.upperBound))
        }
        var longest = capabilities.shutterRange.upperBound
        if case .video(let video) = mode { longest = min(longest, 1 / video.rate.value) }
        var result = wanted
        result.aperture = limit(wanted.aperture, capabilities.apertureRange)
        result.shutterSeconds = limit(wanted.shutterSeconds, capabilities.shutterRange.lowerBound...longest)
        result.iso = limit(wanted.iso, capabilities.isoRange)
        return result
    }

    private static func usualLayout(for mode: CaptureMode) -> CaptureLayout {
        switch mode {
        case .photo: .photo
        case .video(let video): video.source == .log2 || video.source == .log2OpenGate ? .singleStream : .rawDual
        }
    }

    private static func frameKind(for layout: CaptureLayout) -> FrameKind? {
        switch layout {
        case .singleStream: .log2YCbCr
        case .rawDual: .rawPreviewYCbCr
        case .photo: .photoPreview
        case .movieFile: nil
        }
    }
}
