import AVFoundation
import CamCore
import CoreVideo
import Foundation
import Synchronization
import Testing
import VideoToolbox
@testable import ProCam

private struct Broken: Error {}

private let width = 640, height = 360, frameCount = 48
private let neutral = Look(id: "cube.neutral709", name: "Neutral 709", kind: .cube(file: "bundle:neutral709.cube", input: .appleLog2))
private let mode = VideoMode(source: .log2, width: width, height: height, rate: .fps24, codec: .hevc10)

/// Eight areas, four across and two down, as 10-bit Apple Log 2 codes.
private let patches: [FakePattern.Pixel] = [
    .init(y: 492, cb: 512, cr: 512), .init(y: 64, cb: 512, cr: 512), .init(y: 700, cb: 512, cr: 512), .init(y: 400, cb: 512, cr: 512),
    .init(y: 420, cb: 480, cr: 600), .init(y: 520, cb: 450, cr: 470), .init(y: 380, cb: 600, cr: 490), .init(y: 600, cb: 490, cr: 540),
]

/// An Apple Log 2 picture as the camera delivers it.
private func makePicture() throws -> CVPixelBuffer {
    var made: CVPixelBuffer?
    let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [String: String](), kCVPixelBufferMetalCompatibilityKey: true]
    CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                        attributes as CFDictionary, &made)
    let buffer = try #require(made)
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
    let chroma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1))
    let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
    for y in 0..<height {
        for x in 0..<width {
            let patch = patches[y * 2 / height * 4 + x * 4 / width]
            luma.storeBytes(of: patch.y << 6, toByteOffset: y * lumaRow + x * 2, as: UInt16.self)
            guard x.isMultiple(of: 2), y.isMultiple(of: 2) else { continue }
            chroma.storeBytes(of: patch.cb << 6, toByteOffset: y / 2 * chromaRow + x * 2, as: UInt16.self)
            chroma.storeBytes(of: patch.cr << 6, toByteOffset: y / 2 * chromaRow + x * 2 + 2, as: UInt16.self)
        }
    }
    CVBufferSetAttachment(buffer, kCVImageBufferLogTransferFunctionKey, kCVImageBufferLogTransferFunction_AppleLog2, .shouldPropagate)
    CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
    return buffer
}

private func makeFrame(_ picture: CVPixelBuffer) throws -> CameraFrame {
    var description: CMVideoFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: picture, formatDescriptionOut: &description)
    var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: picture,
                                             formatDescription: try #require(description), sampleTiming: &timing,
                                             sampleBufferOut: &sample)
    let info = FrameInfo(ptsSeconds: 0, lens: .wide24, iso: 0, shutterSeconds: 0, aperture: 0, infoIsFromFrame: false)
    return CameraFrame(sampleBuffer: try #require(sample), pixelBuffer: picture, kind: .log2YCbCr, colour: .appleLog2, info: info)
}

/// Two seconds of a quiet tone, mono, 16 bits.
private func makeSound() throws -> CMSampleBuffer {
    var format = AudioStreamBasicDescription(
        mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 2,
        mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
    var description: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &format, layoutSize: 0, layout: nil,
                                   magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description)
    let values = (0..<96_000).map { Int16(3000 * sin(Double($0) * 2 * .pi * 440 / 48_000)) }
    var block: CMBlockBuffer?
    CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: values.count * 2,
                                       blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                       dataLength: values.count * 2, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
    let data = try #require(block)
    try values.withUnsafeBytes { raw in
        guard let start = raw.baseAddress,
              CMBlockBufferReplaceDataBytes(with: start, blockBuffer: data, offsetIntoDestination: 0,
                                            dataLength: raw.count) == noErr else { throw Broken() }
    }
    var sample: CMSampleBuffer?
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: kCFAllocatorDefault, dataBuffer: data, formatDescription: try #require(description),
        sampleCount: values.count, presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sample)
    return try #require(sample)
}

/// A take of 48 frames with sound, the wrong way up like some real ones.
private func makeTake(at url: URL) async throws {
    let writer = try writeTake(to: url)
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? Broken() }
}

private func writeTake(to url: URL) throws -> AVAssetWriter {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.hevc.rawValue, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String],
    ])
    video.mediaTimeScale = 24_000
    video.transform = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: CGFloat(width), ty: CGFloat(height))
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
    let tone = try makeSound()
    let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: CMSampleBufferGetFormatDescription(tone))
    writer.add(video)
    writer.add(sound)
    #expect(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    let picture = try makePicture()
    #expect(sound.append(tone))
    sound.markAsFinished()
    for index in 0..<frameCount {
        while !video.isReadyForMoreMediaData {
            guard writer.status == .writing else { throw writer.error ?? Broken() }
            usleep(2000)
        }
        #expect(adaptor.append(picture, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 24)))
    }
    video.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frameCount), timescale: 24))
    return writer
}

/// What a file holds.
private struct Contents {
    var duration = CMTime.zero
    var size = CGSize.zero
    var transform = CGAffineTransform.identity
    var tags: [CFString: String] = [:]
    var times: [Double] = []
    var sound = Data()
    var soundFormat: AudioStreamBasicDescription?

    init(of url: URL) async throws {
        let asset = AVURLAsset(url: url)
        duration = try await asset.load(.duration)
        let video = try #require(try await asset.loadTracks(withMediaType: .video).first)
        (size, transform) = try await video.load(.naturalSize, .preferredTransform)
        let format = try #require(try await video.load(.formatDescriptions).first)
        for key in [kCMFormatDescriptionExtension_ColorPrimaries, kCMFormatDescriptionExtension_TransferFunction,
                    kCMFormatDescriptionExtension_YCbCrMatrix] {
            tags[key] = CMFormatDescriptionGetExtension(format, extensionKey: key) as? String
        }
        try readSamples(of: video, in: asset) {
            if $0.numSamples > 0 { times.append($0.presentationTimeStamp.seconds) }
        }
        times.sort()        // they are stored in the order of decoding
        let tone = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        soundFormat = try await tone.load(.formatDescriptions).first?.audioStreamBasicDescription
        try readSamples(of: tone, in: asset) {
            if let data = $0.dataBuffer { sound.append(try data.dataBytes()) }
        }
    }
}

private func readSamples(of track: AVAssetTrack, in asset: AVAsset, settings: [String: Any]? = nil,
                         each: (CMSampleBuffer) throws -> Void) throws {
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? Broken() }
    while let sample = output.copyNextSampleBuffer() { try each(sample) }
    guard reader.status == .completed else { throw reader.error ?? Broken() }
}

/// One picture from the middle of a file, not converted.
private func picture(in url: URL) async throws -> CVPixelBuffer {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let settings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange]
    var count = 0, middle: CVPixelBuffer?
    try readSamples(of: track, in: asset, settings: settings) {
        guard let picture = $0.imageBuffer else { return }
        if count == frameCount / 2 { middle = picture }
        count += 1
    }
    #expect(count == frameCount)
    return try #require(middle)
}

/// The code a patch gets in a finished copy, from the formulas in CamCore.
private func finishedCode(of patch: FakePattern.Pixel) throws -> (y: Double, cb: Double, cr: Double) {
    let colour = FrameColour.appleLog2, y = Double(patch.y), cb = Double(patch.cb), cr = Double(patch.cr)
    let light = CubeLook.apply(try CubeLook.neutral709(), input: .appleLog2, strength: 1, rec2020: colour.linearRec2020(y: y, cb: cb, cr: cr),
                               log2Code: colour.nonlinearRGB(y: y, cb: cb, cr: cr))
    return FinishColour.yCbCr10(codes: FinishColour.codes(p3: light))
}

private func compare(_ got: FakePattern.Pixel, _ wanted: (y: Double, cb: Double, cr: Double), within limit: Double, _ name: String) {
    let isNear = abs(Double(got.y) - wanted.y) <= limit && abs(Double(got.cb) - wanted.cb) <= limit
        && abs(Double(got.cr) - wanted.cr) <= limit
    #expect(isNear, "\(name): \(got), wanted \(wanted)")
}

private struct Bench {
    let folders = AppFolders.temporary()
    let movie: URL
    let partial: URL
    var plan = TakePlan(mode: mode, stop: .mm24, fileName: "take.mov", usesProStorage: false, recordsAudio: true)

    init() async throws {
        movie = try folders.takes().appending(path: "take.mov")
        partial = movie.deletingLastPathComponent().appending(path: ".finishing-test.mov")
        plan.look = neutral
        try await makeTake(at: movie)
    }

    func order(framing: FramingGuide = .none, freeBytes: Int64 = 100_000_000_000) -> FinishOrder {
        FinishOrder(job: FinishJob(takeID: plan.id, look: neutral, preset: .share, framing: framing, seed: 7), movie: movie,
                    plan: plan, partial: partial, luts: LUTFiles(folders: folders), usualPixelsPerSecond: nil, freeBytes: { freeBytes })
    }

    var hasPartial: Bool { FileManager.default.fileExists(atPath: partial.path) }
}

/// One after the other, because the Simulator has only a slow encoder.
@Suite(.serialized) struct FinishTests {
    @Test func theShadersMatchTheMaths() throws {
        let job = FinishJob(takeID: UUID(), look: neutral, preset: .share, seed: 7)
        let plan = TakePlan(mode: mode, stop: .mm24, fileName: "take.mov", usesProStorage: false, recordsAudio: true)
        let renderer = try FinishRenderer(job: job, plan: plan, width: width, height: height, colour: .appleLog2,
                                          luts: LUTFiles(folders: .temporary()))
        let made = try renderer.finish(renderer.start(makeFrame(makePicture())))
        for (index, patch) in patches.enumerated() {
            let got = try pixel(of: made, x: index % 4 * 160 + 80, y: index / 4 * 180 + 90)
            compare(got, try finishedCode(of: patch), within: 5, "patch \(index)")
        }
    }

    @Test(.timeLimit(.minutes(2))) func aCopyKeepsEveryFrameAndTheSound() async throws {
        let bench = try await Bench()
        let reports = Mutex(0)
        let progress = try await FinishWork.make(bench.order(), gate: FinishGate()) { _ in reports.withLock { $0 += 1 } }
        #expect(progress.frames == frameCount && progress.totalFrames == frameCount)
        #expect(progress.fraction == 1 && progress.workedSeconds > 0)
        #expect(reports.withLock { $0 } > 0)

        let take = try await Contents(of: bench.movie), copy = try await Contents(of: bench.partial)
        #expect(take.times.count == frameCount)
        #expect(copy.times.count == frameCount)
        #expect(zip(take.times, copy.times).allSatisfy { abs($0 - $1) < 0.0005 })
        #expect(abs(take.duration.seconds - 2) < 0.001)
        #expect(abs(copy.duration.seconds - take.duration.seconds) < 0.001)
        #expect(copy.size == CGSize(width: width, height: height))
        #expect(copy.transform == take.transform)
        #expect(copy.tags == [
            kCMFormatDescriptionExtension_ColorPrimaries: kCMFormatDescriptionColorPrimaries_ITU_R_709_2 as String,
            kCMFormatDescriptionExtension_TransferFunction: kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String,
            kCMFormatDescriptionExtension_YCbCrMatrix: kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2 as String,
        ])
        #expect(take.sound.count == 192_000)
        #expect(copy.sound == take.sound)
        #expect(copy.soundFormat?.mFormatID == kAudioFormatLinearPCM && copy.soundFormat?.mSampleRate == 48_000)

        let middle = try await picture(in: bench.partial)
        for (index, patch) in patches.enumerated() {
            let got = try pixel(of: middle, x: index % 4 * 160 + 80, y: index / 4 * 180 + 90)
            compare(got, try finishedCode(of: patch), within: 16, "patch \(index) after encoding twice")
        }
    }

    @Test(.timeLimit(.minutes(2))) func theFramingGuideCropsTheCopy() async throws {
        let bench = try await Bench()
        _ = try await FinishWork.make(bench.order(framing: .r1x1), gate: FinishGate()) { _ in }
        let copy = try await Contents(of: bench.partial)
        let wanted = FramingGuide.r1x1.rect(width: width, height: height)
        #expect(copy.size == CGSize(width: wanted.width, height: wanted.height) && wanted.width < width)
        #expect(copy.times.count == frameCount)
        // The two patches in the middle of the upper half now lie left and right.
        let middle = try await picture(in: bench.partial)
        for index in 1...2 {
            let got = try pixel(of: middle, x: index * 160 + 80 - wanted.x, y: 90 - wanted.y)
            compare(got, try finishedCode(of: patches[index]), within: 16, "patch \(index)")
        }
    }

    @Test(.timeLimit(.minutes(2))) func aStoppedCopyLeavesNothingAndCanStartAgain() async throws {
        let bench = try await Bench(), gate = FinishGate()
        // The first report comes before the first frame is written.
        await #expect(throws: FinishError.cancelled) {
            _ = try await FinishWork.make(bench.order(), gate: gate) { _ in gate.cancel() }
        }
        #expect(!bench.hasPartial)
        await #expect(throws: FinishError.noSpace) {
            _ = try await FinishWork.make(bench.order(freeBytes: 1_000_000_000), gate: FinishGate()) { _ in }
        }
        #expect(!bench.hasPartial)

        // What an app that was ended has left is written anew.
        try Data("half a copy".utf8).write(to: bench.partial)
        let done = try await FinishWork.make(bench.order(), gate: FinishGate()) { _ in }
        #expect(done.frames == frameCount)
        let copy = try await Contents(of: bench.partial)
        #expect(copy.times.count == frameCount)
    }

    /// The whole app on fakes, with a real movie in its folder.
    @Test(.timeLimit(.minutes(2))) @MainActor func theQueueWaitsStopsAndStartsAgain() async throws {
        let folders = AppFolders.temporary(), store = TakeStore(folders: folders)
        let plan = TakePlan(mode: mode, stop: .mm24, fileName: "", usesProStorage: false, recordsAudio: true, look: neutral)
        var place = try await store.open(TakeSidecar(plan: plan, startedAt: .now, appBuild: "1", phoneModel: "", iosVersion: "",
                                                     calibration: nil, whiteBalance: .init(request: .auto, kelvin: 5600, tint: 0)))
        try await makeTake(at: place.movie)
        place.record.result = TakeResult(plan: place.record.plan, startedAt: .now, durationSeconds: 2, videoFrames: frameCount,
                                         droppedFrames: 0, failedAppends: 0, bytes: 5, firstFrame: nil, endReason: "user")
        try await store.save(place.record, to: place.sidecar)
        var environment = AppEnvironment.fake(folders: folders)
        environment.takeTools = TakeTools(freeBytes: { 100_000_000_000 }, inspect: { _ in MovieFacts(seconds: 2, frames: frameCount) })
        let model = AppModel(environment: environment), photosAreBusy = Broadcaster(true)
        // Not the app's own queue, so that the test decides when photos are waiting.
        let finish = FinishModel(environment: environment, settings: model.settings, camera: model.camera, takes: model.takes,
                                 photosAreBusy: photosAreBusy, banner: model.banner)
        model.sceneChanged(to: .active)
        finish.appBecameActive()
        defer {
            finish.appWentToBackground()
            model.sceneChanged(to: .background)
        }
        try await eventually(20) { model.takes.library.count == 1 && !model.takes.isLoading && model.takes.status == .idle }
        let take = try #require(model.takes.library.first)
        finish.takeFinished(take)
        let job = try #require(finish.queue.jobs.first)
        #expect(job.takeID == take.plan?.id && job.look == neutral && job.preset == .share && job.framing == .none)
        #expect(finish.text(for: job) == "Waits for your photos")
        #expect(finish.runningID == nil)

        // The app is left as soon as the copy runs.
        photosAreBusy.send(false)
        try await eventually(30) { finish.runningID != nil || finish.queue.jobs.isEmpty }
        finish.appWentToBackground()
        try await eventually(30) { finish.runningID == nil }
        let folder = place.movie.deletingLastPathComponent()
        #expect(try !FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.hasPrefix(".finishing") })
        // A very fast Simulator may have been done already.
        if !finish.queue.jobs.isEmpty {
            #expect(finish.queue.jobs.map(\.id) == [job.id] && finish.queue.next?.starts == 0)
        }

        finish.appBecameActive()
        try await eventually(60) { finish.queue.jobs.isEmpty && model.takes.library.first?.copies.count == 1 }
        let copy = try #require(model.takes.library.first?.copies.first)
        #expect(copy.lastPathComponent.hasSuffix("_24mm_LOOK-neutral709.mov"), "\(copy.lastPathComponent)")
        let contents = try await Contents(of: copy)
        #expect(contents.times.count == frameCount)
    }
}
