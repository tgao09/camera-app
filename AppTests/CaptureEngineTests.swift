import AVFoundation
import CamCore
import CoreVideo
import Foundation
import ImageIO
import Testing
@testable import ProCam

private let log2 = FormatChoice.standardMode(.log2)
private let raw = FormatChoice.standardMode(.rawOpenGate)
private let ownLog = FormatChoice.standardMode(.ownLogOpenGate)

// MARK: Layouts

@Test func theBestLayoutComesFirst() {
    #expect(LayoutChoice.candidates(for: .video(log2), failed: []) == [.singleStream, .movieFile])
    #expect(LayoutChoice.candidates(for: .video(FormatChoice.standardMode(.log2OpenGate)), failed: []) == [.singleStream, .movieFile])
    #expect(LayoutChoice.candidates(for: .video(raw), failed: []) == [.rawDual, .movieFile])
    #expect(LayoutChoice.candidates(for: .video(ownLog), failed: []) == [.rawDual])
    #expect(LayoutChoice.candidates(for: .photo(.proRAW48), failed: []) == [.photo])
}

@Test func aFailedLayoutIsSkippedOnThisIOSBuildOnly() {
    var settings = AppSettings()
    settings.remember(.singleStream, for: log2, iosBuild: "24B1", works: false)
    func candidates(_ mode: VideoMode, build: String) -> [CaptureLayout] {
        LayoutChoice.candidates(for: .video(mode), failed: settings.layouts(for: mode, iosBuild: build, thatWork: false))
    }
    #expect(candidates(log2, build: "24B1") == [.movieFile])
    #expect(candidates(raw, build: "24B1") == [.rawDual, .movieFile])
    #expect(candidates(log2, build: "24C1") == [.singleStream, .movieFile])

    settings.remember(.singleStream, for: log2, iosBuild: "24B1", works: true)
    #expect(candidates(log2, build: "24B1") == [.singleStream, .movieFile])
}

@Test func onlyAModeWithoutAnotherWayIsHidden() {
    #expect(LayoutChoice.isHidden(.video(ownLog), failed: [.rawDual]))
    // Two ways and both failed: it starts over, or the app would be without its main mode until the next update.
    #expect(LayoutChoice.candidates(for: .video(log2), failed: [.singleStream, .movieFile]) == [.singleStream, .movieFile])
    #expect(!LayoutChoice.isHidden(.video(log2), failed: [.singleStream, .movieFile]))
}

@Test func onlyTheLayoutsOwnFaultsCount() {
    #expect(CameraError.isLayoutFault(CameraError.layout("no frames")))
    #expect(CameraError.isLayoutFault(ObjCError(call: "addOutput", exception: "NSInvalidArgumentException", reason: "")))
    #expect(CameraError.isLayoutFault(AVError(.unknown)))
    #expect(!CameraError.isLayoutFault(AVError(.diskFull)))
    #expect(!CameraError.isLayoutFault(CameraError.interrupted))
    #expect(!CameraError.isLayoutFault(CameraError.storage(.notConfigured)))
    #expect(!CameraError.isLayoutFault(CancellationError()))
    #expect(CameraError.isLayoutFault(RecordError.codecNotOffered(.proRes422HQ)))
    #expect(CameraError.isLayoutFault(RecordError.system(AVError(.unknown))))
    #expect(!CameraError.isLayoutFault(RecordError.system(AVError(.diskFull))))
    #expect(!CameraError.isLayoutFault(RecordError.fileExists))
}

// MARK: What frames say about themselves

@Test func colorTagsAreRead() {
    func colour(log: CFString? = nil, transfer: CFString? = nil, primaries: CFString? = nil, matrix: CFString? = nil) -> FrameColour {
        FrameColour(log: log as String?, transfer: transfer as String?, primaries: primaries as String?,
                    matrix: matrix as String?, isFullRange: false, bitDepth: 10, missing: .untagged)
    }
    let apple = colour(log: kCVImageBufferLogTransferFunction_AppleLog2, matrix: kCVImageBufferYCbCrMatrix_ITU_R_2020)
    #expect(apple == .appleLog2)
    let hlg = colour(transfer: kCVImageBufferTransferFunction_ITU_R_2100_HLG,
                     primaries: kCVImageBufferColorPrimaries_ITU_R_2020, matrix: kCVImageBufferYCbCrMatrix_ITU_R_2020)
    #expect(hlg.transfer == .hlg && hlg.primaries == .rec2020 && hlg.matrix == .bt2020)
    let none = colour()
    #expect(none.transfer == FrameColour.untagged.transfer && none.bitDepth == 10 && !none.isFullRange)
}

@Test func exposureComesFromExif() throws {
    let exif: [String: Any] = [
        kCGImagePropertyExifExposureTime as String: NSNumber(value: 1.0 / 48),
        kCGImagePropertyExifISOSpeedRatings as String: [NSNumber(value: 800)],
        kCGImagePropertyExifFNumber as String: NSNumber(value: 1.8),
    ]
    let exposure = try #require(FrameExposure(exif: exif))
    #expect(exposure.iso == 800 && exposure.aperture == 1.8)
    #expect(abs(exposure.shutterSeconds - 1.0 / 48) < 1e-9)
    #expect(FrameExposure(exif: nil) == nil)
    #expect(FrameExposure(exif: [kCGImagePropertyExifFNumber as String: NSNumber(value: 1.8)]) == nil)
}

// MARK: The engine without a camera, as in the Simulator

#if targetEnvironment(simulator)
private func makeEngine(_ change: (inout AppSettings) -> Void = { _ in }) -> CaptureEngine {
    let settings = SettingsStore(folders: .temporary())
    settings.update(change)
    return CaptureEngine(settings: settings, storage: FakeProStorage(), recorderFactory: { _, _ in FakeRecorder() })
}

private func latest(_ engine: CaptureEngine) async throws -> CameraSnapshot {
    var values = await engine.snapshots().makeAsyncIterator()
    let snapshot = await values.next()
    return try #require(snapshot)
}

@Test func withoutACameraItSaysSo() async throws {
    let engine = makeEngine()
    try await within { await engine.start() }
    let snapshot = try await latest(engine)
    #expect(snapshot.phase == .failed(CameraError.unsupportedPhone.localizedDescription))
    #expect(snapshot.capabilities == nil)
    await #expect(throws: CameraError.noTake) { try await engine.stopRecording(reason: "user") }
    let plan = TakePlan(mode: log2, stop: .mm24, fileName: "a.mov", usesProStorage: false, recordsAudio: false)
    await #expect(throws: CameraError.notRunning) {
        try await engine.startRecording(plan, to: .temporaryDirectory.appending(path: "a.mov"))
    }
    try await within { await engine.stop() }
    #expect(try await latest(engine).phase == .idle)
}

@Test func theSettingsPickTheFirstMode() async throws {
    let engine = makeEngine {
        $0.defaultVideoSource = .rawOpenGate
        $0.defaultFrameRate = FrameRate(frames: 25)
    }
    #expect(try await latest(engine).mode == .video(FormatChoice.standardMode(.rawOpenGate, rate: FrameRate(frames: 25))))
}
#endif

@Test func openGateRefusesTheCropsAndDropsThem() async throws {
    let engine = CaptureEngine(settings: SettingsStore(folders: .temporary()), storage: FakeProStorage(),
                               recorderFactory: { _, _ in FakeRecorder() })
    try await engine.select(.mm48)      // before the start it is only remembered
    try await engine.apply(.video(raw), layout: nil)
    var values = await engine.snapshots().makeAsyncIterator()
    let next = await values.next()
    let snapshot = try #require(next)
    #expect(snapshot.stop == .mm24 && snapshot.mode == .video(raw))
    await #expect(throws: CameraError.notOffered(.mm48)) { try await engine.select(.mm48) }
}

// MARK: The model

/// Answers one exposure request with a change, as a phone does that refuses a mix.
@MainActor @Test func aRefusalReachesTheNextRequest() async throws {
    let camera = FakeCamera(supportsExposure: { $0.isFullyManual })
    let model = CameraModel(camera: camera, banner: BannerModel())
    model.setIris(.manual(2.8))
    try await eventually { model.snapshot.exposureChange != nil }
    #expect(model.snapshot.exposure.isFullyManual)
    let iso = model.snapshot.exposure.iso
    model.setIris(.manual(4))
    try await eventually { model.snapshot.exposure.aperture == .manual(4) }
    #expect(model.snapshot.exposure.iso == iso)
    #expect(model.snapshot.exposureChange == nil)
}

@MainActor @Test func aNewFrameRateKeepsTheAngleOfTheNextRequest() async throws {
    let camera = FakeCamera()
    let model = CameraModel(camera: camera, banner: BannerModel())
    try await eventually { model.snapshot.mode != nil }
    model.setShutterAngle(180)
    try await eventually { model.snapshot.exposure.shutterSeconds == .manual(1.0 / 48) }
    await model.apply(.video(FormatChoice.standardMode(.log2, rate: FrameRate(frames: 30))))
    try await eventually { model.framesPerSecond == 30 }
    model.setISO(.manual(400))
    try await eventually { model.snapshot.exposure.iso == .manual(400) }
    let seconds = try #require(model.snapshot.exposure.shutterSeconds.manualValue)
    #expect(abs(seconds - 1.0 / 60) < 1e-9)
}

@MainActor @Test func aMessageIsShownOnce() async throws {
    let camera = FakeCamera()
    let banner = BannerModel()
    let model = CameraModel(camera: camera, banner: banner)
    camera.simulate { $0.message = CameraMessage("Too bright") }
    try await eventually { banner.message?.text == "Too bright" }
    banner.dismiss()
    camera.simulate { $0.thermal = .fair }
    try await eventually { model.snapshot.thermal == .fair }
    #expect(banner.message == nil)
}
