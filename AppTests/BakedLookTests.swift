import AVFoundation
import CamCore
import CoreVideo
import Foundation
import Metal
import Synchronization
import Testing
@testable import ProCam

private let mode = VideoMode(source: .log2, width: 640, height: 360, rate: .fps24, codec: .hevc10)
private let neutral = Look(id: "cube.neutral709", name: "Neutral 709", kind: .cube(file: "bundle:neutral709.cube", input: .appleLog2))
private let skin = FakePattern.Pixel(y: 420, cb: 480, cr: 600)

/// A Log 2 frame of one color, as the camera delivers it.
private func makeFrame(_ index: Int) throws -> CameraFrame {
    var made: CVPixelBuffer?
    let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [String: String](), kCVPixelBufferMetalCompatibilityKey: true]
    CVPixelBufferCreate(kCFAllocatorDefault, mode.width, mode.height, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                        attributes as CFDictionary, &made)
    let buffer = try #require(made)
    CVPixelBufferLockBaseAddress(buffer, [])
    for (plane, values) in [[skin.y, skin.y], [skin.cb, skin.cr]].enumerated() {
        let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
        let row = (0..<mode.width / 2).flatMap { _ in values.map { $0 << 6 } }, bytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
        for line in 0..<CVPixelBufferGetHeightOfPlane(buffer, plane) {
            row.withUnsafeBytes { raw in
                if let start = raw.baseAddress { base.advanced(by: line * bytes).copyMemory(from: start, byteCount: raw.count) }
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    CVBufferSetAttachment(buffer, kCVImageBufferLogTransferFunctionKey, kCVImageBufferLogTransferFunction_AppleLog2, .shouldPropagate)
    CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
    let info = FrameInfo(ptsSeconds: Double(2400 + index) / 24, lens: .wide24, iso: 400, shutterSeconds: 1.0 / 48,
                         aperture: 1.8, infoIsFromFrame: true)
    let frame = CameraFrame(rendered: buffer, at: CMTime(value: CMTimeValue(2400 + index), timescale: 24),
                            duration: CMTime(value: 1, timescale: 24), info: info)
    return try #require(frame)
}

/// Draws nothing, and says after a few frames that it is too slow.
private final class TiredFrames: TakeFrameMaking {
    let input = FrameKind.log2YCbCr
    private let count = Mutex(0)

    func prepare(for plan: TakePlan) throws -> TakeFrameFormat {
        TakeFrameFormat(width: plan.fileWidth, height: plan.mode.height, videoSettings: BakedLookFrames.videoSettings(for: plan))
    }

    func encode(_ frame: CameraFrame, into output: CVPixelBuffer, commands: any MTLCommandBuffer) throws {
        let number = count.withLock { count in
            count += 1
            return count
        }
        if number > 5 { throw RecordError.cannotKeepUp }
        FinishPasses.tag(output)
    }
}

private struct Bench {
    let folders = AppFolders.temporary()
    let recorder: OwnLogRecorder
    let url: URL
    let plan: TakePlan

    init(maker: (any TakeFrameMaking)? = nil, squeeze: Double? = nil, look: Look? = neutral) throws {
        url = try folders.takes().appending(path: "test.mov")
        plan = TakePlan(mode: mode, stop: .mm24, fileName: "test.mov", usesProStorage: false, recordsAudio: false, look: look,
                        bakesLook: true, squeeze: squeeze)
        let maker = maker ?? BakedLookFrames(luts: LUTFiles(folders: folders), usesEngine: false)
        // The Simulator's GPU isn't what this is about, so no frame is dropped for being late.
        recorder = OwnLogRecorder(maker: maker, settings: SettingsStore(folders: folders), storage: ProStorage(),
                                  patience: .seconds(2), gpuPatience: .seconds(20), mostInFlight: 48)
    }

    func start() async throws {
        try await recorder.start(plan, to: url, setup: RecorderSetup(videoSettings: [:], metadata: [], timeScale: 24_000,
                                                                     rotationDegrees: 0, movieOutput: nil))
    }

    func feed(_ frames: Range<Int>) async throws {
        for index in frames {
            recorder.consume(try makeFrame(index))
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

/// One after the other, because the Simulator has only a slow encoder.
@Suite(.serialized) struct BakedLookTests {
    @Test(.timeLimit(.minutes(1))) func theFileHoldsTheLookStretchedAndTagged() async throws {
        let bench = try Bench(squeeze: 1.33)
        try await bench.start()
        // Fewer than the recorder needs to call the Simulator's GPU too slow.
        try await bench.feed(0..<20)
        let result = try await bench.recorder.stop(reason: "user")
        #expect(result.endReason == "user" && result.videoFrames == 20 && result.droppedFrames == 0, "\(result)")

        let asset = AVURLAsset(url: bench.url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let size = try await track.load(.naturalSize)
        #expect(size == CGSize(width: Anamorphic.width(640, stretchedBy: 1.33), height: 360))
        let description = try #require(try await track.load(.formatDescriptions).first)
        let extensions = try #require(CMFormatDescriptionGetExtensions(description) as? [String: Any])
        #expect(extensions[kCVImageBufferLogTransferFunctionKey as String] == nil, "\(extensions)")
        #expect(extensions[kCVImageBufferTransferFunctionKey as String] as? String == kCVImageBufferTransferFunction_ITU_R_709_2 as String)
        #expect(extensions[kCVImageBufferColorPrimariesKey as String] as? String == kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
        #expect(extensions[kCVImageBufferYCbCrMatrixKey as String] as? String == kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String)

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
        ])
        reader.add(output)
        #expect(reader.startReading())
        let sample = try #require(output.copyNextSampleBuffer())
        let picture = try #require(sample.imageBuffer)
        let got = try pixel(of: picture, x: 400, y: 180)

        let colour = FrameColour.appleLog2, y = Double(skin.y), cb = Double(skin.cb), cr = Double(skin.cr)
        let light = CubeLook.apply(try CubeLook.neutral709(), input: .appleLog2, strength: 1,
                                   rec2020: colour.linearRec2020(y: y, cb: cb, cr: cr), log2Code: colour.nonlinearRGB(y: y, cb: cb, cr: cr))
        let wanted = FinishColour.yCbCr10(codes: FinishColour.codes(p3: light))
        let isNear = abs(Double(got.y) - wanted.y) <= 10 && abs(Double(got.cb) - wanted.cb) <= 10 && abs(Double(got.cr) - wanted.cr) <= 10
        #expect(isNear, "\(got), wanted \(wanted)")
    }

    @Test(.timeLimit(.minutes(1))) func aLookThatIsTooSlowEndsTheTakeAtOnceAndKeepsTheFile() async throws {
        let bench = try Bench(maker: TiredFrames())
        try await bench.start()
        try await bench.feed(0..<12)
        let statuses = bench.recorder.statuses()
        let text = try await within {
            for await status in statuses { if case .failed(let text) = status { return text } }
            throw TimedOut()
        }
        #expect(text == bench.plan.tooSlowNote)
        let result = try await bench.recorder.stop(reason: "error: \(text)")
        #expect(result.endReason == TakeResult.tooSlow && !result.isError && result.note == bench.plan.tooSlowNote)
        #expect(result.videoFrames == 5 && result.droppedFrames == 0, "\(result)")
        #expect(FileManager.default.fileExists(atPath: bench.url.path))
    }

    @Test func aTakeWithoutALookDoesNotStart() async throws {
        let bench = try Bench(look: nil)
        await #expect(throws: RecordError.self) { try await bench.start() }
    }

    @Test(.timeLimit(.minutes(1))) @MainActor func theSwitchBelongsToOneModeAndToThisLaunch() async throws {
        let folders = AppFolders.temporary(), model = AppModel(environment: .fake(folders: folders))
        model.sceneChanged(to: .active)
        defer { model.sceneChanged(to: .background) }
        try await eventually { model.screen.recordState == .ready }
        model.settings.usesFilmEngineLive = false       // the engine has nothing to do here
        model.looks.videoLook = nil
        #expect(model.baked.isOffered && !model.baked.isOn && !model.takes.bakesLook)

        model.baked.isOn = true
        #expect(model.baked.isOn && model.baked.showsNote)
        #expect(!model.takes.bakesLook)                 // there is no look yet
        model.baked.noteWasRead()
        model.looks.videoLook = neutral
        #expect(model.takes.bakesLook)

        await model.camera.apply(.video(FormatChoice.standardMode(.log2OpenGate)))
        try await eventually { model.camera.snapshot.mode?.video?.source == .log2OpenGate }
        #expect(model.baked.isOffered && !model.baked.isOn && !model.takes.bakesLook)
        model.baked.isOn = true
        #expect(model.baked.isOn && !model.baked.showsNote)     // said once
        await model.camera.apply(.video(FormatChoice.standardMode(.rawOpenGate)))
        try await eventually { model.camera.snapshot.mode?.video?.source == .rawOpenGate }
        #expect(!model.baked.isOffered && !model.baked.isOn && !model.takes.bakesLook)
        await model.camera.apply(.video(FakeCamera.log2Mode))
        try await eventually { model.camera.snapshot.mode == .video(FakeCamera.log2Mode) }
        #expect(model.takes.bakesLook)

        await model.environment.settings.flush()
        let next = AppModel(environment: .fake(folders: folders))
        #expect(!next.baked.isOn && next.settings.hasReadBakedLookNote)
    }

    @Test(.timeLimit(.minutes(1))) @MainActor func theTakeKeepsItsLookAndGetsNoCopy() async throws {
        let storage = FakeProStorage()
        var environment = AppEnvironment.fake()
        environment.proStorage = storage
        environment.camera = FakeCamera(recorderFactory: { _, _ in FakeRecorder(storage: storage, writesFile: true) })
        environment.takeTools = TakeTools(freeBytes: { 100_000_000_000 }, inspect: { _ in MovieFacts(seconds: 5, frames: 120) })
        let model = AppModel(environment: environment)
        model.sceneChanged(to: .active)
        defer { model.sceneChanged(to: .background) }
        try await eventually { model.screen.recordState == .ready && !model.takes.isLoading }
        model.settings.usesFilmEngineLive = false
        model.looks.videoLook = neutral
        model.baked.isOn = true
        await model.takes.toggleRecording()
        try await eventually { if case .recording = model.takes.status { true } else { false } }
        model.looks.videoLook = nil
        #expect(model.takes.bakedLook == neutral && model.takes.bakesLook && model.previewSettings.look == neutral)
        await model.takes.toggleRecording()
        try await eventually { model.takes.status == .idle && model.takes.library.count == 1 }
        #expect(model.takes.bakedLook == nil && !model.takes.bakesLook && model.previewSettings.look == nil)
        let take = try #require(model.takes.library.first)
        let plan = try #require(take.plan)
        #expect(plan.bakesLook && plan.look == neutral && plan.fileName.hasSuffix("_BAKED.mov"))
        #expect(model.finish.queue.jobs.isEmpty && model.finish.reasonAgainst(take) != nil)
    }
}

/// Called by `screenshotsOfTheMainScreen`, so that only one window is on screen at a time.
@MainActor func takeScreenshotsOfTheBakedLook() async throws {
    let model = AppModel(environment: .fake())
    model.sceneChanged(to: .active)
    defer { model.sceneChanged(to: .background) }
    try await eventually { model.screen.recordState == .ready }
    model.settings.usesFilmEngineLive = false
    model.settings.hasReadBakedLookNote = true
    model.looks.videoLook = neutral
    model.baked.isOn = true
    try await screenshot(model, "baked-ready")
    model.screen.isDrawerOpen = true
    try await screenshot(model, "baked-drawer")
    model.screen.isDrawerOpen = false
    model.takes.status = .recording(seconds: 12, dropped: 0)
    try await screenshot(model, "baked-recording")
    model.takes.status = .idle
}
