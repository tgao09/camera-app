import AVFoundation
import CamCore
import CoreVideo
import Foundation
import Testing
import VideoToolbox
@testable import ProCam

private struct NoSample: Error {}

/// A small Apple Log 2 frame, all grey.
private func makeFrame(_ index: Int, width: Int = 640, height: Int = 360) throws -> CameraFrame {
    var made: CVPixelBuffer?
    let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [String: String]()]
    CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                        attributes as CFDictionary, &made)
    let buffer = try #require(made)
    CVPixelBufferLockBaseAddress(buffer, [])
    for plane in 0..<2 {
        let start = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
        let count = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane) / 2
        start.assumingMemoryBound(to: UInt16.self).update(repeating: UInt16(plane == 0 ? 492 : 512) << 6, count: count)
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    CVBufferSetAttachment(buffer, kCVImageBufferLogTransferFunctionKey,
                          kCVImageBufferLogTransferFunction_AppleLog2, .shouldPropagate)
    CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)

    var description: CMVideoFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                 formatDescriptionOut: &description)
    // The camera's frames carry no duration.
    var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: CMTimeValue(2400 + index), timescale: 24),
                                    decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                             formatDescription: try #require(description), sampleTiming: &timing,
                                             sampleBufferOut: &sample)
    let info = FrameInfo(ptsSeconds: Double(2400 + index) / 24, lens: .wide24, iso: 400, shutterSeconds: 1.0 / 48,
                         aperture: 1.8, infoIsFromFrame: true)
    return CameraFrame(sampleBuffer: try #require(sample), pixelBuffer: buffer, kind: .log2YCbCr, colour: .appleLog2, info: info)
}

/// The sound of one frame's time: a quiet tone.
private func makeSound(_ index: Int, rate: Double = 48_000, channels: UInt32 = 1) throws -> CMSampleBuffer {
    let count = Int(rate / 24)
    var format = AudioStreamBasicDescription(
        mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 2 * channels,
        mFramesPerPacket: 1, mBytesPerFrame: 2 * channels, mChannelsPerFrame: channels, mBitsPerChannel: 16, mReserved: 0)
    var description: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &format, layoutSize: 0, layout: nil,
                                   magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description)
    let values = (0..<count).flatMap { frame -> [Int16] in
        [Int16](repeating: Int16(3000 * sin(Double(index * count + frame) * 2 * .pi * 440 / rate)), count: Int(channels))
    }
    let bytes = values.count * 2
    var block: CMBlockBuffer?
    CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes,
                                       blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                       dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
    let data = try #require(block)
    try values.withUnsafeBytes { raw in
        guard let start = raw.baseAddress,
              CMBlockBufferReplaceDataBytes(with: start, blockBuffer: data, offsetIntoDestination: 0,
                                            dataLength: bytes) == noErr else { throw NoSample() }
    }
    var sample: CMSampleBuffer?
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: kCFAllocatorDefault, dataBuffer: data, formatDescription: try #require(description),
        sampleCount: count, presentationTimeStamp: CMTime(value: CMTimeValue(2400 + index), timescale: 24),
        packetDescriptions: nil, sampleBufferOut: &sample)
    return try #require(sample)
}

private struct Bench {
    let folders = AppFolders.temporary()
    let settings: SettingsStore
    let recorder: SampleRecorder
    let url: URL
    let mode = VideoMode(source: .log2, width: 640, height: 360, rate: .fps24, codec: .hevc10)

    init() throws {
        settings = SettingsStore(folders: folders)
        // The Simulator's encoder can fall behind while other tests run. That isn't what these tests are about.
        recorder = SampleRecorder(settings: settings, storage: ProStorage(), patience: .seconds(2))
        url = try folders.takes().appending(path: "test.mov")
    }

    func plan(sound: Bool = true, proStorage: Bool = false) -> TakePlan {
        TakePlan(mode: mode, stop: .mm24, fileName: "test.mov", usesProStorage: proStorage, recordsAudio: sound)
    }

    var setup: RecorderSetup {
        RecorderSetup(videoSettings: [AVVideoCodecKey: AVVideoCodecType.hevc.rawValue, AVVideoWidthKey: 640, AVVideoHeightKey: 360,
                                      AVVideoCompressionPropertiesKey: [AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String]],
                      metadata: [], timeScale: 24_000, rotationDegrees: 180, movieOutput: nil)
    }

    /// Frames at twice their real speed, so that a slow Simulator keeps up.
    func feed(_ frames: some Sequence<Int>, sound: (Int) throws -> CMSampleBuffer?) async throws {
        for index in frames {
            // Real sound is ahead of the picture.
            if let sample = try sound(index) { recorder.consumeAudio(sample) }
            recorder.consume(try makeFrame(index))
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func countSamples(_ type: AVMediaType) async throws -> Int {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: type).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        #expect(reader.startReading())
        var count = 0
        while let sample = output.copyNextSampleBuffer() { count += sample.numSamples }
        return count
    }
}

/// One after the other, so that the encodes don't slow each other down and cost frames.
@Suite(.serialized) struct RecorderTests {
    @Test(.timeLimit(.minutes(1))) func aTakeKeepsEveryFrameItsSoundAndTheLogTag() async throws {
        let bench = try Bench()
        try await bench.recorder.start(bench.plan(), to: bench.url, setup: bench.setup)
        bench.recorder.consumeAudio(try makeSound(-1))      // before the picture, so it must not be in the file
        try await bench.feed(0..<48) { try makeSound($0) }
        let result = try await bench.recorder.stop(reason: "user")

        #expect(result.endReason == "user")
        #expect(result.videoFrames == 48, "\(result)")
        #expect(result.droppedFrames == 0)
        #expect(result.failedAppends == 0)
        #expect(abs(result.durationSeconds - 2) < 0.001)
        #expect(result.firstFrame?.iso == 400)
        #expect(result.bytes > 0)
        let rate = try #require(bench.settings.value.bytesPerSecond[bench.mode.settingsKey])
        #expect(abs(rate - Double(result.bytes) / result.durationSeconds) < 1)

        let asset = AVURLAsset(url: bench.url)
        let duration = try await asset.load(.duration)
        #expect(abs(duration.seconds - 2) < 0.03)
        let frames = try await bench.countSamples(.video)
        #expect(frames == 48)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let (descriptions, turn) = try await track.load(.formatDescriptions, .preferredTransform)
        let description = try #require(descriptions.first)
        let extensions = try #require(CMFormatDescriptionGetExtensions(description) as? [String: Any])
        #expect(extensions[kCVImageBufferLogTransferFunctionKey as String] as? String
                == kCVImageBufferLogTransferFunction_AppleLog2 as String, "\(extensions)")
        #expect(turn.a == -1 && turn.tx == 640 && turn.ty == 360)
        let sound = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let soundRange = try await sound.load(.timeRange)
        #expect(abs(soundRange.duration.seconds - 2) < 0.1)
    }

    @Test(.timeLimit(.minutes(1))) func anotherMicrophoneInTheMiddleKeepsTheTake() async throws {
        let bench = try Bench()
        try await bench.recorder.start(bench.plan(), to: bench.url, setup: bench.setup)
        try await bench.feed(0..<24) { index in
            index < 12 ? try makeSound(index, channels: 2) : try makeSound(index, rate: 24_000)
        }
        let result = try await bench.recorder.stop(reason: "user")
        #expect(result.endReason == "user")
        #expect(result.videoFrames == 24)
        let sound = try #require(try await AVURLAsset(url: bench.url).loadTracks(withMediaType: .audio).first)
        let range = try await sound.load(.timeRange)
        #expect(abs(range.duration.seconds - 1) < 0.1)
    }

    @Test(.timeLimit(.minutes(1))) func missingFramesAreCountedAndNotFilled() async throws {
        let bench = try Bench()
        try await bench.recorder.start(bench.plan(sound: false), to: bench.url, setup: bench.setup)
        try await bench.feed([0, 1, 2, 5, 6, 7]) { _ in nil }
        let result = try await bench.recorder.stop(reason: "user")
        #expect(result.videoFrames == 6)
        #expect(result.droppedFrames == 2)
        #expect(abs(result.durationSeconds - 8.0 / 24) < 0.001)
        let frames = try await bench.countSamples(.video)
        #expect(frames == 6)
    }

    @Test(.timeLimit(.minutes(1))) func aSmallerFrameEndsTheTake() async throws {
        let bench = try Bench()
        try await bench.recorder.start(bench.plan(sound: false), to: bench.url, setup: bench.setup)
        bench.recorder.consume(try makeFrame(0, width: 320, height: 180))
        var statuses = bench.recorder.statuses().makeAsyncIterator()
        let status = await statuses.next()
        guard case .failed = status else {
            Issue.record("status is \(String(describing: status))")
            return
        }
        let result = try await bench.recorder.stop(reason: "user")
        #expect(result.endReason == "error: wrong frame size")
        #expect(result.videoFrames == 0)
        #expect(!FileManager.default.fileExists(atPath: bench.url.path))
        #expect(bench.settings.value.bytesPerSecond.isEmpty)
        await #expect(throws: RecordError.self) { try await bench.recorder.stop(reason: "user") }
    }

    @Test(.timeLimit(.minutes(1))) func aTakeWithoutFramesLeavesNoFile() async throws {
        let bench = try Bench()
        try await bench.recorder.start(bench.plan(), to: bench.url, setup: bench.setup)
        let result = try await bench.recorder.stop(reason: "user")
        #expect(result.endReason == "error: no frames")
        #expect(!FileManager.default.fileExists(atPath: bench.url.path))
    }

    @Test func anExistingFileIsNeverReplaced() async throws {
        let bench = try Bench()
        try Data("keep me".utf8).write(to: bench.url)
        await #expect(throws: RecordError.self) {
            try await bench.recorder.start(bench.plan(), to: bench.url, setup: bench.setup)
        }
        let kept = try Data(contentsOf: bench.url)
        #expect(kept == Data("keep me".utf8))
    }

    @Test(.enabled(if: AVProVideoStorage.shared == nil, "this device has Pro Video Storage"))
    func aTakeThatNeedsProStorageIsRefusedWithoutIt() async throws {
        let bench = try Bench()
        #expect(ProStorage().state.status == .unsupported)
        await #expect(throws: RecordError.self) {
            try await bench.recorder.start(bench.plan(proStorage: true), to: bench.url, setup: bench.setup)
        }
    }

    @Test func proResInsideThePhoneNeedsProStorage() async throws {
        let bench = try Bench()
        var plan = bench.plan()
        plan.mode.codec = .proRes422HQ
        let wrong = plan
        await #expect(throws: RecordError.self) {
            try await bench.recorder.start(wrong, to: bench.url, setup: bench.setup)
        }
    }

    @Test func proStorageStates() {
        let gigabyte = 1_000_000_000
        #expect(ProStorage.state(initial: 0, remaining: 0, isBusy: false).status == .notConfigured)
        #expect(ProStorage.state(initial: -1, remaining: -1, isBusy: false).status == .error)
        #expect(ProStorage.state(initial: 40 * gigabyte, remaining: gigabyte, isBusy: true).status == .busy)
        #expect(ProStorage.state(initial: 40 * gigabyte, remaining: gigabyte, isBusy: false)
                == ProStorageState(status: .ready, initialBytes: 40_000_000_000, remainingBytes: 1_000_000_000))
    }

    @Test func theFactoryChoosesByPlanThenLayout() throws {
        let settings = SettingsStore(folders: .temporary())
        let factory = Recorders.factory(settings: settings, storage: ProStorage(),
                                        calibrations: CalibrationStore(folders: .temporary()), luts: LUTFiles(folders: .temporary()))
        var plan = TakePlan(mode: FakeCamera.log2Mode, stop: .mm24, fileName: "a.mov", usesProStorage: true, recordsAudio: true)
        let single = try factory(plan, .singleStream), raw = try factory(plan, .rawDual), movie = try factory(plan, .movieFile)
        #expect(single is SampleRecorder && raw is SampleRecorder && movie is MovieFileRecorder)
        plan.bakesLook = true
        let baked = try factory(plan, .singleStream)
        #expect(baked is OwnLogRecorder)
        plan.bakesLook = false
        plan.mode.source = .ownLogOpenGate
        let own = try factory(plan, .rawDual)
        #expect(own is OwnLogRecorder)
    }
}

/// Steadied frames arrive late: old ones after the start, and the last ones after the stop.
@Test func aSteadiedTakeHasTheFramesBetweenTheButtons() async throws {
    let hub = FrameHub(), recorder = FakeRecorder()
    let plan = TakePlan(mode: FormatChoice.standardMode(.log2), stop: .mm24, fileName: "a.mov", usesProStorage: false, recordsAudio: false)
    let frames = try (0..<10).map { try makeFrame($0) }
    try await recorder.start(plan, to: .temporaryDirectory, setup: RecorderSetup(videoSettings: [:], metadata: [], timeScale: 0,
                                                                                 rotationDegrees: 0, movieOutput: nil))
    // Nothing counts until the recorder is ready for sound too.
    hub.setRecorder(recorder, from: .positiveInfinity)
    hub.deliver(frames[0], isRecorded: true, isShown: false)
    hub.beginTake(at: frames[3].sampleBuffer.presentationTimeStamp)
    for frame in frames[1..<6] { hub.deliver(frame, isRecorded: true, isShown: false) }
    hub.endTake(at: frames[7].sampleBuffer.presentationTimeStamp)
    hub.deliver(frames[6], isRecorded: true, isShown: false)
    #expect(!hub.hasPassedEnd)
    // The live picture is ahead, and says nothing about the recorded frames.
    hub.deliver(frames[9], isRecorded: false, isShown: true)
    #expect(!hub.hasPassedEnd)
    for frame in frames[7...] { hub.deliver(frame, isRecorded: true, isShown: false) }
    #expect(hub.hasPassedEnd)
    let result = try await recorder.stop(reason: "user")
    #expect(result.videoFrames == 4 && hub.counts.frames == 10)
}
