import AVFoundation
import CamCore
import CoreVideo
import Foundation
import Metal
import Synchronization
import Testing
@testable import ProCam

private let level: UInt16 = 674         // middle grey with the values below
private let ownLog = VideoMode(source: .ownLogOpenGate, width: 640, height: 480, rate: .fps24, codec: .hevc10)

private let greyRow = (0..<ownLog.width / 2).flatMap { _ in BayerPacking.littleEndian.bytes(level, level) }

/// A grey `btp2` frame with the color values that a camera frame carries.
private func makeRAW(_ index: Int, hasValues: Bool = true) throws -> CameraFrame {
    var made: CVPixelBuffer?
    CVPixelBufferCreate(kCFAllocatorDefault, ownLog.width, ownLog.height, BayerDeveloper.rawFormat,
                        [kCVPixelBufferIOSurfacePropertiesKey: [String: String]()] as [CFString: Any] as CFDictionary, &made)
    let buffer = try #require(made)
    CVPixelBufferLockBaseAddress(buffer, [])
    let base = try #require(CVPixelBufferGetBaseAddress(buffer))
    let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
    for row in 0..<ownLog.height { base.advanced(by: row * bytesPerRow).copyMemory(from: greyRow, byteCount: greyRow.count) }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    if hasValues {
        // The camera sees exactly Apple's primaries, so equal samples are grey.
        let matrix = Gamut.awgToXYZ.rows.map { Float($0) }.withUnsafeBytes { Data($0) }
        let values: [(CFString, Any)] = [
            (kCVPixelBufferVersatileBayerKey_BayerPattern, 0), (kCVPixelBufferProResRAWKey_BlackLevel, 256),
            (kCVPixelBufferProResRAWKey_WhiteLevel, 4095), (kCVPixelBufferProResRAWKey_WhiteBalanceRedFactor, 1.0),
            (kCVPixelBufferProResRAWKey_WhiteBalanceBlueFactor, 1.0), (kCVPixelBufferProResRAWKey_ColorMatrix, matrix),
        ]
        for (key, value) in values { CVBufferSetAttachment(buffer, key, value as CFTypeRef, .shouldPropagate) }
    }
    let info = FrameInfo(ptsSeconds: Double(2400 + index) / 24, lens: .wide24, iso: 400, shutterSeconds: 1.0 / 48,
                         aperture: 1.8, infoIsFromFrame: true)
    let time = CMTime(value: CMTimeValue(2400 + index), timescale: 24)
    let drawn = CameraFrame(rendered: buffer, at: time, duration: CMTime(value: 1, timescale: 24), info: info)
    let frame = try #require(drawn)
    return CameraFrame(sampleBuffer: frame.sampleBuffer, pixelBuffer: buffer, kind: .bayer12, colour: .untagged, info: info)
}

/// Draws nothing, and may be slow or fail.
private final class PretendFrames: TakeFrameMaking {
    let input = FrameKind.bayer12
    let work: @Sendable (Int) throws -> Void
    private let count = Mutex(0)
    init(_ work: @escaping @Sendable (Int) throws -> Void) { self.work = work }

    func prepare(for plan: TakePlan) throws -> TakeFrameFormat {
        TakeFrameFormat(width: plan.mode.width, height: plan.mode.height, videoSettings: OwnLogFrames.videoSettings(for: plan.mode))
    }

    func encode(_ frame: CameraFrame, into output: CVPixelBuffer, commands: any MTLCommandBuffer) throws {
        let number = count.withLock { count in
            defer { count += 1 }
            return count
        }
        try work(number)
        BayerDeveloper.tagAsLog2(output)
    }
}

private struct Bench {
    let folders = AppFolders.temporary()
    let settings: SettingsStore
    let recorder: OwnLogRecorder
    let url: URL
    let plan = TakePlan(mode: ownLog, stop: .mm24, fileName: "test.mov", usesProStorage: false, recordsAudio: false)

    init(maker: (any TakeFrameMaking)? = nil, mostInFlight: Int = 3) throws {
        settings = SettingsStore(folders: folders)
        url = try folders.takes().appending(path: "test.mov")
        let maker = maker ?? OwnLogFrames(calibrations: CalibrationStore(folders: folders), record: nil)
        recorder = OwnLogRecorder(maker: maker, settings: settings, storage: ProStorage(), patience: .seconds(2),
                                  gpuPatience: .seconds(20),
                                  mostInFlight: mostInFlight)
    }

    func start() async throws {
        try await recorder.start(plan, to: url, setup: RecorderSetup(videoSettings: [:], metadata: [], timeScale: 24_000,
                                                                     rotationDegrees: 0, movieOutput: nil))
    }

    func feed(_ frames: Range<Int>, hasValues: Bool = true) async throws {
        for index in frames {
            recorder.consume(try makeRAW(index, hasValues: hasValues))
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Waits until the recorder asks for the end of the take, as the capture engine does.
    func failure() async throws -> String {
        let statuses = recorder.statuses()
        return try await within {
            for await status in statuses { if case .failed(let text) = status { return text } }
            throw TimedOut()
        }
    }
}

/// One after the other, so that the encodes don't slow each other down.
@Suite(.serialized) struct OwnLogTests {
    @Test(.timeLimit(.minutes(1))) func bayerFramesBecomeAPlayableLogFile() async throws {
        // The Simulator's GPU isn't what this is about, so no frame is dropped for being late.
        let bench = try Bench(mostInFlight: 48)
        try await bench.start()
        try await bench.feed(0..<48)
        let result = try await bench.recorder.stop(reason: "user")
        #expect(result.endReason == "user")
        #expect(result.videoFrames == 48, "\(result)")
        #expect(result.droppedFrames == 0 && result.failedAppends == 0)
        #expect(abs(result.durationSeconds - 2) < 0.001)

        let asset = AVURLAsset(url: bench.url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let description = try #require(try await track.load(.formatDescriptions).first)
        let extensions = try #require(CMFormatDescriptionGetExtensions(description) as? [String: Any])
        #expect(extensions[kCVImageBufferLogTransferFunctionKey as String] as? String
                == kCVImageBufferLogTransferFunction_AppleLog2 as String, "\(extensions)")
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
        ])
        reader.add(output)
        #expect(reader.startReading())
        var count = 0
        while let sample = output.copyNextSampleBuffer() {
            guard let picture = sample.imageBuffer else { continue }
            count += 1
            guard count == 24 else { continue }
            // Middle grey is code 492. The encoder may be a little off.
            let middle = try pixel(of: picture, x: 320, y: 240)
            #expect(abs(Int(middle.y) - 492) <= 4 && abs(Int(middle.cb) - 512) <= 4 && abs(Int(middle.cr) - 512) <= 4, "\(middle)")
        }
        #expect(count == 48)
    }

    @Test(.timeLimit(.minutes(1))) func framesWithoutColourValuesEndTheTake() async throws {
        let bench = try Bench(mostInFlight: 48)
        try await bench.start()
        try await bench.feed(0..<8, hasValues: false)
        let text = try await bench.failure()
        #expect(text == RecordError.noColourValues.localizedDescription)
        let result = try await bench.recorder.stop(reason: "error: \(text)")
        #expect(result.endReason == "error: \(RecordError.noColourValues.reason)")
        #expect(result.videoFrames == 0)
    }

    @Test(.timeLimit(.minutes(1))) func aPhoneThatIsTooSlowEndsTheTakeAndKeepsTheFile() async throws {
        let bench = try Bench(maker: PretendFrames { if $0 >= 3 { Thread.sleep(forTimeInterval: 0.4) } })
        try await bench.start()
        try await bench.feed(0..<30)
        let text = try await bench.failure()
        #expect(text == TakeResult.tooSlowNote)
        let result = try await bench.recorder.stop(reason: "error: \(text)")
        #expect(result.endReason == TakeResult.tooSlow)
        #expect(result.videoFrames >= 3 && result.droppedFrames >= 5, "\(result)")
        #expect(FileManager.default.fileExists(atPath: bench.url.path))
    }

    @Test(.timeLimit(.minutes(1))) func aSlowStartIsCountedButDoesNotEndTheTake() async throws {
        let bench = try Bench(maker: PretendFrames { if $0 == 0 { Thread.sleep(forTimeInterval: 0.6) } })
        try await bench.start()
        try await bench.feed(0..<40)
        let result = try await bench.recorder.stop(reason: "user")
        #expect(result.endReason == "user")
        #expect(result.videoFrames >= 3 && result.droppedFrames >= 5, "\(result)")
    }

    @Test(.timeLimit(.minutes(1))) func aFrameThatFailsIsCountedAndTheTakeGoesOn() async throws {
        let bench = try Bench(maker: PretendFrames { if $0 == 5 { throw BayerError.noMemory } }, mostInFlight: 48)
        try await bench.start()
        try await bench.feed(0..<12)
        let result = try await bench.recorder.stop(reason: "user")
        #expect(result.endReason == "user")
        #expect(result.videoFrames == 11 && result.droppedFrames == 1, "\(result)")
        await #expect(throws: RecordError.self) { try await bench.recorder.stop(reason: "user") }
    }
}

@Test func theBenchDecidesWhetherOwnLogIsOffered() throws {
    var settings = AppSettings()
    #expect(!settings.ownLogOffer.allows(ownLog, lens: .wide24))
    let matrix = Gamut.awgToXYZ.rows.map { "\($0)" }.joined(separator: " ")
    let name = "rawDual.decoded."
    let checks = [
        BenchCheckResult(id: 9, name: "", status: .passed, values: [
            "live.missing": .text("black level, white level, color matrix"), "\(name)missing": .text("none"),
            "\(name)\(kCVPixelBufferProResRAWKey_BlackLevel as String)": .text("4096"),
            "\(name)\(kCVPixelBufferProResRAWKey_WhiteLevel as String)": .text("65520"),
            "\(name)\(kCVPixelBufferProResRAWKey_ColorMatrix as String)": .text(matrix),
            "\(name)\(kCVPixelBufferProResRAWKey_WhiteBalanceRedFactor as String)": .text("2.1"),
        ]),
        BenchCheckResult(id: 12, name: "", status: .passed, values: ["alone.gpu95thMs": .number(20), "hevc10.frames": .number(720)]),
    ]
    settings.ownLog = OwnLogRecord(checks: checks)
    settings = try SettingsStore.decode(JSONEncoder().encode(settings))
    #expect(settings.ownLogOffer.allows(ownLog, lens: .wide24))
    #expect(!settings.ownLogOffer.allows(ownLog, lens: .tele100))
    let known = BayerFrameValues(described: settings.ownLog?.decoded ?? [:])
    #expect(known.blackLevel == 4096 && known.whiteLevel == 65520 && known.cameraToXYZ == Gamut.awgToXYZ)
    #expect(known.missing == ["pattern", "red factor", "blue factor"])      // gains never come from a file

    settings.ownLog = OwnLogRecord(checks: checks, iosBuild: "older")
    #expect(!settings.ownLogOffer.allows(ownLog, lens: .wide24))
}
