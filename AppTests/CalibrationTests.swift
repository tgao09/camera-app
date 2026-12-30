import AVFoundation
import CamCore
import CoreVideo
import Foundation
import Testing
@testable import ProCam

/// A camera in front of a lamp that is far too bright. Every channel clips by a known model, with noise on top.
/// `tellsExposure` false is a phone whose frames carry no Exif: the values it shows run ahead of the picture, and
/// `exposureSettledPTS` says when the picture has followed.
actor LampCamera: CameraControlling {
    static let red = ClipModel(headroomStops: 3.1, kneeISO: 230)
    static let green = ClipModel(headroomStops: 3.3, kneeISO: 250)
    static let blue = ClipModel(headroomStops: 3.2, kneeISO: 280)

    private struct NoPreviewLayer: CameraPreviewSource {
        func attach(to layer: AVCaptureVideoPreviewLayer) {}
        func detach(from layer: AVCaptureVideoPreviewLayer) {}
    }

    nonisolated let previewSource: any CameraPreviewSource = NoPreviewLayer()
    nonisolated let state: Broadcaster<CameraSnapshot>
    private let source: LampSource
    private let supportsExposure: @Sendable (ExposureRequest) -> Bool
    /// The f-numbers set by hand, without repetitions.
    private(set) var irises: [Double] = []

    init(light: Double = 12, tellsExposure: Bool = true,
         supportsExposure: @escaping @Sendable (ExposureRequest) -> Bool = { _ in true }) {
        self.supportsExposure = supportsExposure
        var snapshot = CameraSnapshot()
        snapshot.mode = .video(FakeCamera.log2Mode)
        snapshot.layout = .singleStream
        snapshot.capabilities = Self.capabilities(of: .wide24)
        snapshot.readout = CameraReadout(aperture: 1.48, shutterSeconds: 1.0 / 48, iso: 100, lensPosition: 0.7, kelvin: 5600,
                                         tint: 0, meterOffsetEV: 0, isFocusing: false)
        let state = Broadcaster(snapshot)
        self.state = state
        source = LampSource(light: light, tellsExposure: tellsExposure) { time in
            state.update { $0.exposureSettledPTS = time }
        }
    }

    /// RAW is left out, because the Simulator has no Bayer frames. Only the 24 mm lens has the small open gate.
    private static func capabilities(of lens: Lens) -> LensCapabilities {
        var all = FakeCamera.capabilities(of: lens)
        all.videoModes.removeAll { $0.isRAW || (lens != .wide24 && $0.source == .log2OpenGate) }
        return all
    }

    func snapshots() -> AsyncStream<CameraSnapshot> { state.stream() }
    func start() {
        state.update { $0.phase = .running }
        source.start()
    }
    func stop() {
        source.stop()
        state.update { $0.phase = .idle }
    }
    func apply(_ mode: CaptureMode, layout: CaptureLayout?) throws {
        try check(mode, on: state.value.stop.lens)
        state.update { $0.mode = mode }
    }
    private func check(_ mode: CaptureMode?, on lens: Lens) throws {
        guard case .video(let video) = mode, Self.capabilities(of: lens).videoModes.contains(video) else {
            throw FakeCameraError("This lens doesn't have the mode.")
        }
    }
    func select(_ stop: FocalStop) throws {
        try check(state.value.mode, on: stop.lens)
        state.update {
            $0.stop = stop
            $0.capabilities = Self.capabilities(of: stop.lens)
        }
    }
    func set(steadiness: Steadiness) { state.update { $0.steadiness = steadiness } }
    func set(exposure wanted: ExposureRequest) {
        let now = state.value
        guard let readout = now.readout else { return }
        let resolution = resolveExposure(wanted, readout: readout, lastAccepted: now.exposure, supports: supportsExposure)
        let request = resolution.request
        let new = state.update {
            $0.exposureSettledPTS = nil
            $0.exposure = request
            $0.requestedExposure = wanted
            $0.exposureChange = request == wanted && !resolution.wasRefused ? nil : resolution
            $0.readout?.aperture = request.aperture.manualValue ?? 1.48
            $0.readout?.shutterSeconds = request.shutterSeconds.manualValue ?? 1.0 / 48
            $0.readout?.iso = request.iso.manualValue ?? 100
        }
        if let iris = request.aperture.manualValue, iris != irises.last { irises.append(iris) }
        if let readout = new.readout {
            source.expose(.init(iso: readout.iso, shutter: readout.shutterSeconds, aperture: readout.aperture))
        }
    }
    func set(focus: FocusRequest) { state.update { $0.focus = focus } }
    func set(whiteBalance: WhiteBalanceRequest) {
        state.update {
            $0.whiteBalance = whiteBalance
            if case .manual(let kelvin, _) = whiteBalance { $0.readout?.kelvin = kelvin }
        }
    }
    func setConsumers(_ consumers: [any FrameConsumer]) { source.setConsumers(consumers) }
    func startRecording(_ plan: TakePlan, to url: URL) async throws { throw FakeCameraError("No takes here.") }
    func stopRecording(reason: String) async throws -> TakeResult { throw FakeCameraError("No takes here.") }
    func capturePhoto(_ mode: PhotoMode) async throws -> CapturedPhoto { throw FakeCameraError("No photos here.") }
    func diagnostics() async -> CameraDiagnostics {
        CameraDiagnostics(layout: "singleStream", hardwareCost: 0, videoCodecs: [], outputPixelFormats: ["x420"],
                          droppedFrames: 0, framesCarryExif: false, formats: [])
    }
}

/// Sends 250 small frames a second, so that a run takes seconds. A new exposure shows after three more frames.
/// `@unchecked Sendable`: every variable is only touched on `queue`.
final class LampSource: @unchecked Sendable {
    struct Exposure: Equatable, Sendable { var iso: Double; var shutter: Double; var aperture: Double }

    private static let width = 320, height = 180
    private let queue = DispatchQueue(label: "procam.lamp", qos: .userInteractive)
    private let light: Double
    private let tellsExposure: Bool
    private let onSettled: @Sendable (Double) -> Void
    private var timer: (any DispatchSourceTimer)?
    private var consumers: [any FrameConsumer] = []
    private var shown = Exposure(iso: 100, shutter: 1.0 / 48, aperture: 1.48)
    private var coming: (exposure: Exposure, frames: Int)?
    private var picture: CVPixelBuffer?
    private var frame: Int64 = 0
    private var noise: UInt64 = 88_172_645_463_325_252

    /// `light` is the lamp at ISO 100, 1/48 s and f/1.48, in stops above middle grey.
    init(light: Double, tellsExposure: Bool, onSettled: @escaping @Sendable (Double) -> Void) {
        self.light = light
        self.tellsExposure = tellsExposure
        self.onSettled = onSettled
    }

    func setConsumers(_ consumers: [any FrameConsumer]) { queue.async { self.consumers = consumers } }
    func expose(_ exposure: Exposure) { queue.async { self.coming = (exposure, 3) } }

    func start() {
        queue.async { [weak self] in
            guard let self, self.timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(4), leeway: .milliseconds(1))
            timer.setEventHandler { [weak self] in self?.deliver() }
            timer.resume()
            self.timer = timer
        }
    }

    func stop() {
        queue.async {
            self.timer?.cancel()
            self.timer = nil
        }
    }

    private func deliver() {
        frame += 1
        let time = CMTime(value: frame, timescale: 24)
        if let next = coming {
            if next.frames == 0 {
                coming = nil
                if next.exposure != shown { picture = nil }
                shown = next.exposure
                if !tellsExposure { onSettled(time.seconds) }
            } else {
                coming = (next.exposure, next.frames - 1)
            }
        }
        if picture == nil { picture = paint() }
        guard let picture, let sample = Self.sample(picture, at: time) else { return }
        let told = tellsExposure ? shown : coming?.exposure ?? shown
        let info = FrameInfo(ptsSeconds: time.seconds, lens: .wide24, iso: told.iso, shutterSeconds: told.shutter,
                             aperture: told.aperture, infoIsFromFrame: tellsExposure)
        let frame = CameraFrame(sampleBuffer: sample, pixelBuffer: picture, kind: .log2YCbCr, colour: .appleLog2, info: info)
        for consumer in consumers { consumer.consume(frame) }
    }

    private static func sample(_ buffer: CVPixelBuffer, at time: CMTime) -> CMSampleBuffer? {
        var description: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                     formatDescriptionOut: &description)
        guard let description else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 24), presentationTimeStamp: time,
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                 formatDescription: description, sampleTiming: &timing,
                                                 sampleBufferOut: &sample)
        return sample
    }

    /// The lamp covers 80% of the middle. Around it is a dim ramp.
    private func paint() -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true,
                                           kCVPixelBufferIOSurfacePropertiesKey: [String: String]()]
        guard CVPixelBufferCreate(kCFAllocatorDefault, Self.width, Self.height, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                                  attributes as CFDictionary, &made) == kCVReturnSuccess, let buffer = made,
              CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)

        let scene = light + log2(shown.iso / 100 * shown.shutter * 48 * pow(1.48 / shown.aperture, 2))
        func code(_ clip: ClipModel) -> Double { min(AppleLog.encode(0.18 * exp2(scene)), clip.code(iso: shown.iso)) }
        let lamp = FakePattern.pixel(r: code(LampCamera.red), g: code(LampCamera.green), b: code(LampCamera.blue))
        func isLamp(_ x: Int) -> Bool { (96..<224).contains(x) }
        for y in 0..<Self.height {
            for x in 0..<Self.width {
                let clean = isLamp(x) ? Double(lamp.y) : Double(200 + x)
                let value = UInt16(max(0, clean + noiseStep() * 1.2).rounded())
                luma.storeBytes(of: value << 6, toByteOffset: y * lumaStride + x * 2, as: UInt16.self)
            }
        }
        for y in 0..<Self.height / 2 {
            for x in 0..<Self.width / 2 {
                let at = y * chromaStride + x * 4
                chroma.storeBytes(of: (isLamp(x * 2) ? lamp.cb : 512) << 6, toByteOffset: at, as: UInt16.self)
                chroma.storeBytes(of: (isLamp(x * 2) ? lamp.cr : 512) << 6, toByteOffset: at + 2, as: UInt16.self)
            }
        }
        return buffer
    }

    /// Four throws of a die, scaled to a spread of 1. The same in every run.
    private func noiseStep() -> Double {
        noise ^= noise << 13
        noise ^= noise >> 7
        noise ^= noise << 17
        let sum = (0..<4).reduce(0.0) { $0 + Double((noise >> ($1 * 16)) & 0xFFFF) / 65_535 }
        return (sum - 2) * 1.732
    }
}

private func expectTheLamp(_ calibration: LensCalibration) {
    for (curve, truth) in [(calibration.red, LampCamera.red), (calibration.green, LampCamera.green),
                           (calibration.blue, LampCamera.blue)] {
        guard case .model(let found, _) = curve else {
            Issue.record("expected a model, got \(curve)")
            continue
        }
        #expect(abs(found.headroomStops - truth.headroomStops) < 0.05)
        #expect(abs(found.kneeISO / truth.kneeISO - 1) < 0.1)
    }
}

/// Keeps the real preview, because the screenshots need it.
@MainActor private func makeRunningModel(_ camera: LampCamera, folders: AppFolders = .temporary()) async throws -> AppModel {
    var environment = AppEnvironment.fake(folders: folders)
    environment.camera = camera
    let model = AppModel(environment: environment)
    model.sceneChanged(to: .active)
    try await eventually { model.camera.snapshot.phase == .running }
    return model
}

@Test(arguments: [true, false]) func theCalibratorFindsTheClipPoints(tellsExposure: Bool) async throws {
    let camera = LampCamera(tellsExposure: tellsExposure)
    let calibrator = await Calibrator(camera: camera, lens: .wide24)
    await camera.setConsumers([calibrator])
    await camera.start()
    let record = try await within(60) { try await calibrator.run() }
    await camera.stop()
    expectTheLamp(record.calibration)
    #expect(record.points.count == ClipMeasurement.isoSteps.count)
    let isEveryPointGood = (record.points + record.variants.map(\.point)).allSatisfy(\.isComplete)
    #expect(isEveryPointGood && record.variants.count == 6)
    #expect(record.calibration.notes == [])
    #expect(record.rawCheck == "Not checked, no RAW mode")
    #expect(calibrator.statuses.value.isFound)
}

/// The blades make a noise, so they only move when the lamp is bright enough to learn something at f/4.
@Test(arguments: [(12.0, true), (6.5, false)]) func theIrisOnlyMovesForABrightLamp(light: Double, moves: Bool) async throws {
    let camera = LampCamera(light: light)
    let calibrator = await Calibrator(camera: camera, lens: .wide24)
    await camera.setConsumers([calibrator])
    await camera.start()
    let record = try await within(60) { try await calibrator.run() }
    await camera.stop()
    expectTheLamp(record.calibration)
    let irises = await camera.irises
    #expect(irises == (moves ? [1.48, 4, 1.48] : [1.48]))
    #expect(record.calibration.notes == (moves ? [] : [100, 800].map { "f/4 at ISO \($0): not enough light to compare." }))
}

@Test func thePhoneMayKeepTheIris() async throws {
    let camera = LampCamera(supportsExposure: { !$0.isFullyManual })
    let calibrator = await Calibrator(camera: camera, lens: .wide24)
    await camera.setConsumers([calibrator])
    await camera.start()
    let record = try await within(60) { try await calibrator.run() }
    await camera.stop()
    expectTheLamp(record.calibration)
    #expect(record.calibration.notes.count == 1)
    #expect(!record.variants.contains { $0.change == .iris })
}

@Test func aRefusedExposureEndsTheRun() async throws {
    let camera = LampCamera(supportsExposure: { _ in false })
    let calibrator = await Calibrator(camera: camera, lens: .wide24)
    await camera.setConsumers([calibrator])
    await camera.start()
    await #expect(throws: CalibrationError.exposureRefused) {
        _ = try await within(20) { try await calibrator.run() }
    }
    await camera.stop()
}

/// A lamp that is too weak never gets past aiming, and cancelling brings everything back.
@MainActor @Test(arguments: [
    (VideoMode(source: .log2, width: 3840, height: 2160, rate: FrameRate(frames: 25), codec: .proRes422LT), FocalStop.mm48),
    (VideoMode(source: .log2OpenGate, width: 1920, height: 1440, rate: .fps24, codec: .proRes422LT), .mm24),
])
func cancellingPutsTheCameraBack(video: VideoMode, stop: FocalStop) async throws {
    let camera = LampCamera(light: 4)
    let model = try await makeRunningModel(camera)
    defer { model.sceneChanged(to: .background) }
    let mode = CaptureMode.video(video)
    await model.camera.apply(mode)
    await model.camera.select(stop)
    let exposure = ExposureRequest(aperture: .manual(2.8), iso: .manual(320))
    await camera.set(exposure: exposure)
    await camera.set(focus: .manual(0.4))
    await camera.set(whiteBalance: .manual(kelvin: 4300, tint: 7))
    try await eventually { model.camera.snapshot.whiteBalance == .manual(kelvin: 4300, tint: 7) }

    model.calibration.open(.tele100)
    model.calibration.start(on: model)
    try await eventually {
        if case .running(let status) = model.calibration.stage { status.step == .tooDark } else { false }
    }
    #expect(camera.state.value.stop == .mm100 && camera.state.value.focus == .manual(0))
    try await screenshot(model, "calibration-aiming-\(stop.rawValue)")
    model.calibration.close()
    try await eventually { model.calibration.stage == .ready }
    let after = camera.state.value
    #expect(after.mode == mode && after.stop == stop && after.exposure == exposure)
    #expect(after.focus == .manual(0.4) && after.whiteBalance == .manual(kelvin: 4300, tint: 7))
}

@MainActor @Test func aResultIsUsedSavedAndReset() async throws {
    let folders = AppFolders.temporary()
    let camera = LampCamera()
    let model = try await makeRunningModel(camera, folders: folders)
    #expect(model.calibration.zebraLabel(for: model) == "Zebras uncalibrated")
    model.calibration.open(.wide24)
    try await screenshot(model, "calibration-ready")
    let record = try await model.calibration.run(.wide24, on: model)
    #expect(model.calibration.stage == .finished(record))
    try await screenshot(model, "calibration-result")
    // Nothing changes before the person says so.
    #expect(model.previewSettings.calibration == .builtIn(.wide24))
    model.calibration.use(record)
    model.calibration.close()
    #expect(model.previewSettings.calibration == record.calibration)
    #expect(model.calibration.basis(for: model.camera.snapshot) == .measured)
    #expect(model.calibration.zebraLabel(for: model) == nil)
    model.sceneChanged(to: .background)

    let store = CalibrationStore(folders: folders)
    try await eventually { store.load().lenses == [record] }
    let next = AppModel(environment: .fake(folders: folders))
    #expect(next.calibration.records == [.wide24: record])
    #expect(next.banner.message == nil)
    next.calibration.reset(.wide24)
    try await eventually { store.load().lenses.isEmpty }
    #expect(next.previewSettings.calibration == .builtIn(.wide24))
}

@MainActor @Test func anIOSUpdateAsksOnceForANewRun() async throws {
    let folders = AppFolders.temporary()
    let store = CalibrationStore(folders: folders)
    let old = CalibrationRecord(calibration: .builtIn(.tele100), iosBuild: "24A1")
    store.save(CalibrationFile(lenses: [old]))
    await store.flush()
    let model = AppModel(environment: .fake(folders: folders))
    #expect(model.banner.message?.text.hasPrefix("iOS was updated") == true)
    #expect(model.calibration.isOutdated(old))
    #expect(model.calibration.calibration(for: .tele100) == old.calibration)
    try await eventually { store.load().warnedIOSBuild != nil }
    #expect(AppModel(environment: .fake(folders: folders)).banner.message == nil)
}

@MainActor @Test func theZebrasSayWhatTheyRestOn() {
    let model = AppModel(environment: .fake()).calibration
    var snapshot = CameraSnapshot()
    #expect(model.basis(for: snapshot) == nil)
    snapshot.mode = .video(FakeCamera.log2Mode)
    #expect(model.basis(for: snapshot) == .standard)
    snapshot.layout = .movieFile
    #expect(model.basis(for: snapshot) == nil)
    snapshot.layout = .rawDual
    snapshot.mode = .video(FormatChoice.standardMode(.rawOpenGate))
    #expect(model.basis(for: snapshot) == .estimated)
    snapshot.mode = .photo(.proRAW48)
    #expect(model.basis(for: snapshot) == nil)
}

/// The report's reader finds a plain `LensCalibration` with more fields in it.
@Test func aRecordIsACalibrationWithMoreFields() throws {
    let record = CalibrationRecord(calibration: .builtIn(.wide24), iosBuild: "24D45", rawCheck: "fine")
    let data = try JSONEncoder().encode(record)
    let plain = try JSONDecoder().decode(LensCalibration.self, from: data)
    #expect(plain == record.calibration)
    let again = try JSONDecoder().decode(CalibrationRecord.self, from: data)
    #expect(again == record)
}
