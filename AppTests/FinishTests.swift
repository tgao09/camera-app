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

private func patch(x: Int, y: Int) -> FakePattern.Pixel { patches[y * 2 / height * 4 + x * 4 / width] }

/// Grey light on black, `across` and `down` pixels from the middle to its edge.
private func lamp(across: Double, down: Double) -> (Int, Int) -> FakePattern.Pixel {
    { x, y in
        let place = hypot((Double(x) + 0.5 - Double(width) / 2) / across, (Double(y) + 0.5 - Double(height) / 2) / down)
        // The edge is a few pixels wide, so that its place can be measured more finely than one.
        let light = min(max((1 - place) * down / 6 + 0.5, 0), 1)
        return .init(y: UInt16(64 + light * 436), cb: 512, cr: 512)
    }
}

/// How far the light reaches, and where its middle is, in pixels of a finished picture.
private func measureLamp(in picture: CVPixelBuffer) throws -> (width: Double, height: Double, x: Double, y: Double) {
    let columns = CVPixelBufferGetWidth(picture), rows = CVPixelBufferGetHeight(picture)
    CVPixelBufferLockBaseAddress(picture, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
    let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(picture, 0)), row = CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
    func value(_ x: Int, _ y: Int) -> Double { Double(luma.load(fromByteOffset: y * row + x * 2, as: UInt16.self) >> 6) - 64 }
    let full = value(columns / 2, rows / 2)
    var sum = 0.0, x = 0.0, y = 0.0, middleRow = 0.0, middleColumn = 0.0
    for line in 0..<rows {
        for column in 0..<columns {
            let light = max(0, value(column, line)) / full
            sum += light
            x += light * (Double(column) + 0.5)
            y += light * (Double(line) + 0.5)
            if line == rows / 2 { middleRow += light }
            if column == columns / 2 { middleColumn += light }
        }
    }
    return (middleRow, middleColumn, x / sum, y / sum)
}

/// An Apple Log 2 picture as the camera delivers it.
private func makePicture(_ pixel: (Int, Int) -> FakePattern.Pixel = patch) throws -> CVPixelBuffer {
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
            let patch = pixel(x, y)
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

private func makeFrame(_ picture: CVPixelBuffer, seconds: Double = 0) throws -> CameraFrame {
    var description: CMVideoFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: picture, formatDescriptionOut: &description)
    var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: picture,
                                             formatDescription: try #require(description), sampleTiming: &timing,
                                             sampleBufferOut: &sample)
    let info = FrameInfo(ptsSeconds: seconds, lens: .wide24, iso: 0, shutterSeconds: 0, aperture: 0, infoIsFromFrame: false)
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
private func makeTake(at url: URL, frames: Int = frameCount) async throws {
    let writer = try writeTake(to: url, frames: frames)
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? Broken() }
}

private func writeTake(to url: URL, frames: Int) throws -> AVAssetWriter {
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
    for index in 0..<frames {
        while !video.isReadyForMoreMediaData {
            guard writer.status == .writing else { throw writer.error ?? Broken() }
            usleep(2000)
        }
        #expect(adaptor.append(picture, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 24)))
    }
    video.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frames), timescale: 24))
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

    /// The sound always lasts two seconds.
    init(frames: Int = frameCount) async throws {
        movie = try folders.takes().appending(path: "take.mov")
        partial = movie.deletingLastPathComponent().appending(path: ".finishing-test.mov")
        plan.look = neutral
        try await makeTake(at: movie, frames: frames)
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

    @Test func aLogExportStaysLogAndGetsHalation() throws {
        func make(_ effects: LookEffects, _ picture: CVPixelBuffer) throws -> CVPixelBuffer {
            let job = FinishJob(takeID: UUID(), look: .log(effects), preset: .log, seed: 7)
            let plan = TakePlan(mode: mode, stop: .mm24, fileName: "take.mov", usesProStorage: false, recordsAudio: true)
            let renderer = try FinishRenderer(job: job, plan: plan, width: width, height: height, colour: .appleLog2,
                                              luts: LUTFiles(folders: .temporary()))
            return try renderer.finish(renderer.start(makeFrame(picture)))
        }
        // Nothing added: every patch comes out as it went in.
        let plain = try make(LookEffects(), makePicture())
        #expect(CVPixelBufferGetPixelFormatType(plain) == kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange)
        #expect(CVBufferCopyAttachment(plain, kCVImageBufferLogTransferFunctionKey, nil) as? String
            == kCVImageBufferLogTransferFunction_AppleLog2 as String)
        for (index, patch) in patches.enumerated() {
            let got = try pixel(of: plain, x: index % 4 * 160 + 80, y: index / 4 * 180 + 90)
            compare(got, (Double(patch.y), Double(patch.cb), Double(patch.cr)), within: 3, "patch \(index)")
        }
        // The dark beside a lamp turns red, far away it doesn't, and exposure or grain never get in.
        func lamp(_ code: UInt16) throws -> CVPixelBuffer {
            try makePicture { x, y in
                let isLamp = hypot(Double(x) - Double(width) / 2, Double(y) - Double(height) / 2) < 60
                return .init(y: isLamp ? code : 200, cb: 512, cr: 512)
            }
        }
        let picture = try lamp(880)
        let before = try make(LookEffects(exposureEV: 1, grain: 1), picture), after = try make(LookEffects(halation: 1), picture)
        let near = (x: width / 2 + 66, y: height / 2), far = (x: 4, y: 4)
        #expect(try pixel(of: after, x: near.x, y: near.y).cr > pixel(of: before, x: near.x, y: near.y).cr + 4)
        let (one, two) = (try pixel(of: before, x: far.x, y: far.y), try pixel(of: after, x: far.x, y: far.y))
        #expect(abs(Int(one.y) - Int(two.y)) <= 2 && abs(Int(one.cr) - Int(two.cr)) <= 2)
        // At low ISO every lamp ends at 726. White paper at 640 is no lamp. Neither changes itself.
        for (code, glows) in [(UInt16(726), true), (640, false)] {
            let made = try make(LookEffects(halation: 1), lamp(code))
            #expect(try (Int(pixel(of: made, x: near.x, y: near.y).cr) > 520) == glows, "\(code)")
            #expect(try abs(Int(pixel(of: made, x: width / 2, y: height / 2).y) - Int(code)) <= 2, "\(code)")
        }
    }

    private func withFlares(_ effects: LookEffects, _ picture: CVPixelBuffer) throws -> CVPixelBuffer {
        let plan = TakePlan(mode: mode, stop: .mm24, fileName: "take.mov", usesProStorage: false, recordsAudio: true)
        let job = FinishJob(takeID: UUID(), look: .log(effects), preset: .log, seed: 7)
        let renderer = try FinishRenderer(job: job, plan: plan, width: width, height: height, colour: .appleLog2,
                                          luts: LUTFiles(folders: .temporary()))
        return try renderer.finish(renderer.start(makeFrame(picture)))
    }

    private func round(at x: Int, code: UInt16 = 760, cb: Int = 512, cr: Int = 512) throws -> CVPixelBuffer {
        try makePicture { column, row in
            hypot(Double(column - x), Double(row - height / 2)) < 12
                ? .init(y: code, cb: UInt16(cb), cr: UInt16(cr)) : .init(y: 200, cb: 512, cr: 512)
        }
    }

    /// A flare takes its strength from the lamp. Near the lamp it also has the lamp's color, further out the coating's.
    @Test(arguments: [(cb: 440, cr: 590), (cb: 590, cr: 440), (cb: 512, cr: 512)], [0.0, 1])
    func aFlareIsAThinLineInTheChosenColor(lamp: (cb: Int, cr: Int), tint: Double) throws {
        let after = try withFlares(LookEffects(anamorphic: 1, flareTint: tint), round(at: width / 2, cb: lamp.cb, cr: lamp.cr))
        let middle = (x: width / 2, y: height / 2), dark = 200
        let (left, right) = (try pixel(of: after, x: middle.x - 100, y: middle.y), try pixel(of: after, x: middle.x + 100, y: middle.y))
        // The usual coating is blue.
        let wanted = tint > 0 ? (cb: 60, cr: -50) : (cb: lamp.cb - 512, cr: lamp.cr - 512)
        for flare in [left, right] {
            #expect(Int(flare.y) > dark + 50, "\(flare)")
            for (got, wanted) in [(Int(flare.cb) - 512, wanted.cb), (Int(flare.cr) - 512, wanted.cr)] {
                #expect(wanted == 0 ? abs(got) <= 12 : got * wanted.signum() > 15, "\(flare), lamp \(lamp)")
            }
        }
        // Its arms differ, and both fade out before the edge.
        #expect(left.y != right.y)
        #expect(try Int(pixel(of: after, x: middle.x + 40, y: middle.y).y) > Int(right.y) + 40)
        #expect(try Int(pixel(of: after, x: middle.x + 270, y: middle.y).y) < dark + 25)
        // It is thin, and nothing glows around the lamp.
        for down in [-14, 14] { #expect(try Int(pixel(of: after, x: middle.x + 100, y: middle.y + down).y) < dark + 40) }
        #expect(try abs(Int(pixel(of: after, x: middle.x, y: middle.y - 60).y) - dark) <= 2)
    }

    @Test func aFlareGrowsWithItsLampWithoutAStep() throws {
        var last = 200
        for code in stride(from: 560, through: 780, by: 20) {
            let after = try withFlares(LookEffects(anamorphic: 1), round(at: width / 2, code: UInt16(code)))
            let now = try Int(pixel(of: after, x: width / 2 + 60, y: height / 2).y)
            #expect(now >= last - 1 && now - last < 60, "code \(code): \(last) to \(now)")
            last = now
        }
        #expect(last > 300)
    }

    @Test func aFlareFollowsAMovingLampWithoutAStep() throws {
        var last: Int?
        for x in stride(from: 160, through: 480, by: 16) {
            let now = try Int(pixel(of: withFlares(LookEffects(anamorphic: 1), round(at: x)), x: x + 40, y: height / 2).y)
            if let last { #expect(abs(now - last) < 25, "\(x): \(last) to \(now)") }
            last = now
        }
    }

    /// A thin line in the middle and one near each side, equally far out. Too dim for a flare.
    @Test func theLensIsSofterOnOneSide() throws {
        let lines = [24, width / 2, width - 26]
        let picture = try makePicture { x, _ in .init(y: lines.contains(x) || lines.contains(x - 1) ? 400 : 200, cb: 512, cr: 512) }
        let after = try withFlares(LookEffects(anamorphic: 1), picture)
        func peak(_ line: Int, _ y: Int) throws -> Int {
            try (-12...13).map { try Int(pixel(of: after, x: line + $0, y: y).y) }.max() ?? 0
        }
        let row = height / 2
        #expect(try peak(lines[1], row) > 380)
        #expect(try peak(lines[0], row) < peak(lines[2], row) - 8)
        // The same side isn't equally soft at every height either.
        #expect(try abs(peak(lines[2], 8) - peak(lines[2], row)) > 8)
    }

    /// A window is as bright as a lamp, but it would lay a band over the whole picture.
    @Test func aWindowMakesNoFlare() throws {
        let plan = TakePlan(mode: mode, stop: .mm24, fileName: "take.mov", usesProStorage: false, recordsAudio: true)
        let picture = try makePicture { x, y in .init(y: x < 260 && y > 60 && y < 300 ? 760 : 200, cb: 512, cr: 512) }
        let job = FinishJob(takeID: UUID(), look: .log(LookEffects(anamorphic: 1)), preset: .log, seed: 7)
        let renderer = try FinishRenderer(job: job, plan: plan, width: width, height: height, colour: .appleLog2,
                                          luts: LUTFiles(folders: .temporary()))
        let after = try renderer.finish(renderer.start(makeFrame(picture)))
        for y in [70, 120, 180, 240, 290] {
            let seen = try pixel(of: after, x: 340, y: y)
            #expect(abs(Int(seen.y) - 200) <= 4, "row \(y): \(seen)")
        }
    }

    @Test func aSteadyFrameComesFromWhereThePlanSays() throws {
        let picture = try makePicture(lamp(across: 60, down: 60))
        // The camera has moved, so the lamp sits beside the middle, and the plan brings it back there.
        let motions = [SteadyMotion.none, SteadyMotion(degrees: 0, growth: 1, x: 0.04, y: -0.02)]
        let high = Double(height) / Double(width)
        let steady = SteadyPlan(motions: motions, fps: 24, height: high, crop: (1, high))
        let job = FinishJob(takeID: UUID(), look: neutral, preset: .share, seed: 7)
        let plan = TakePlan(mode: mode, stop: .mm24, fileName: "take.mov", usesProStorage: false, recordsAudio: true)
        let renderer = try FinishRenderer(job: job, plan: plan, width: width, height: height, colour: .appleLog2,
                                          luts: LUTFiles(folders: .temporary()), steady: steady)
        for frame in steady.frames {
            let light = try measureLamp(in: renderer.finish(renderer.start(makeFrame(picture))))
            // The lamp is at the middle of the take. Where that is in the export says the plan, backwards.
            let place = frame.back.moved((x: 0, y: 0))
            #expect(abs(light.x - (0.5 + place.x) * Double(width)) < 0.15, "\(light), \(place)")
            #expect(abs(light.y - Double(height) / 2 - place.y * Double(width)) < 0.15, "\(light), \(place)")
        }
    }

    @Test func bentLinesGetStraight() throws {
        // A bright upright line near the right edge, bent the way `SteadyPlan.straightened` says a lens bends it.
        let line = 0.4
        let picture = try makePicture { x, y in
            let seen = (x: (Double(x) + 0.5) / Double(width) - 0.5, y: (Double(y) + 0.5 - Double(height) / 2) / Double(width))
            let bent = SteadyPlan.straightened(x: line, y: seen.y, amount: 1).x
            return .init(y: abs(seen.x - bent) < 0.01 ? 600 : 64, cb: 512, cr: 512)
        }
        let job = FinishJob(takeID: UUID(), look: neutral, preset: .share, seed: 7, straighten: 1)
        let plan = TakePlan(mode: mode, stop: .mm24, fileName: "take.mov", usesProStorage: false, recordsAudio: true)
        let renderer = try FinishRenderer(job: job, plan: plan, width: width, height: height, colour: .appleLog2,
                                          luts: LUTFiles(folders: .temporary()))
        let made = try renderer.finish(renderer.start(makeFrame(picture)))
        let places = try [20, height / 2, height - 20].map { row in
            let codes = try (width / 2..<width).map { Double(try pixel(of: made, x: $0, y: row).y) - 64 }
            return zip(codes.indices, codes).reduce(0) { $0 + Double($1.0) * $1.1 } / codes.reduce(0, +)
        }
        #expect(abs(places[0] - places[1]) < 1.5 && abs(places[2] - places[1]) < 1.5, "\(places)")
    }

    @Test func theSmallPictureShowsTheFrame() throws {
        let small = try #require(try SteadyPicture(makePicture()))
        #expect(small.width == 480 && small.height == 270)
        for (index, patch) in patches.enumerated() {
            let value = small.values[(index / 4 * 135 + 60) * 480 + index % 4 * 120 + 60]
            #expect(abs(value * 65_535 / 64 - Float(patch.y)) < 1, "\(index): \(value)")
        }
    }

    @Test(.timeLimit(.minutes(2))) func anExportThatHoldsStillKeepsEveryFrame() async throws {
        let bench = try await Bench()
        var order = bench.order()
        order.job.holdsStill = true
        let texts = Mutex<Set<Bool>>([])
        let progress = try await FinishWork.make(order, gate: FinishGate()) { progress in texts.withLock { _ = $0.insert(progress.isMeasuring) } }
        #expect(progress.frames == frameCount)
        #expect(progress.steadyProblem == nil)
        // The take doesn't move, so nothing is cropped and the colors stay in their places.
        let made = try await picture(in: bench.partial)
        for index in patches.indices {
            compare(try pixel(of: made, x: index % 4 * 160 + 80, y: index / 4 * 180 + 90), try finishedCode(of: patches[index]), within: 10, "patch \(index)")
        }
    }

    private func makeRenderer(framing: FramingGuide = .none, weave: GateWeave? = nil) throws -> FinishRenderer {
        let job = FinishJob(takeID: UUID(), look: neutral, preset: .share, framing: framing, seed: 7)
        let plan = TakePlan(mode: mode, stop: .mm24, fileName: "take.mov", usesProStorage: false, recordsAudio: true)
        return try FinishRenderer(job: job, plan: plan, width: width, height: height, colour: .appleLog2,
                                  luts: LUTFiles(folders: .temporary()), weave: weave)
    }

    @Test func aCircleStaysRoundAndCentredInTheCopy() throws {
        let picture = try makePicture(lamp(across: 100, down: 100))
        for framing in [FramingGuide.none, .r1x1] {
            let renderer = try makeRenderer(framing: framing)
            let made = try renderer.finish(renderer.start(makeFrame(picture)))
            let size = [CVPixelBufferGetWidth(made), CVPixelBufferGetHeight(made)]
            #expect(size == (framing == .none ? [width, height] : [height, height]))
            let light = try measureLamp(in: made)
            #expect(light.height > 150 && abs(light.width / light.height - 1) < 0.01, "\(framing): \(light)")
            #expect(abs(light.x - Double(size[0]) / 2) < 0.2 && abs(light.y - Double(size[1]) / 2) < 0.2, "\(light)")
        }
    }

    @Test func gateWeaveMovesThePictureAsFarAsItSays() throws {
        let weave = try #require(GateWeave(amount: 1, seed: 7)), renderer = try makeRenderer(weave: weave)
        let still = try makeRenderer(), picture = try makePicture(lamp(across: 100, down: 100))
        let before = try measureLamp(in: still.finish(still.start(makeFrame(picture))))
        for step in 0..<12 {
            // The clock of a take doesn't start at 0.
            let seconds = Double(step) * 0.25, wanted = weave.shift(at: seconds)
            let light = try measureLamp(in: renderer.finish(renderer.start(makeFrame(picture, seconds: 5000 + seconds))))
            let x = light.x - before.x, y = light.y - before.y
            #expect(abs(x - wanted.x * Double(width)) < 0.05 && abs(y - wanted.y * Double(height)) < 0.05, "\(seconds): \(x) \(y)")
            #expect(abs(x) < GateWeave.widthLimit * Double(width) + 0.05 && abs(y) < GateWeave.heightLimit * Double(height) + 0.05)
        }
        // No edge shows, and the colors of plain areas stay.
        let patches = try makeRenderer(weave: weave), made = try patches.finish(patches.start(makeFrame(makePicture())))
        for (x, y) in [(0, 0), (width - 1, 0), (0, height - 1), (width - 1, height - 1), (width / 2 - 80, 90)] {
            compare(try pixel(of: made, x: x, y: y), try finishedCode(of: patch(x: x, y: y)), within: 5, "\(x), \(y)")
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

    /// On the phone the sound often ends a little before the picture. The reader then hands out an empty buffer without a
    /// time, and every export stood still for half a minute and failed.
    @Test(.timeLimit(.minutes(2))) func soundThatEndsEarlyDoesntStopTheExport() async throws {
        let bench = try await Bench(frames: 120)
        let progress = try await FinishWork.make(bench.order(), gate: FinishGate()) { _ in }
        #expect(progress.frames == 120)
        let contents = try await Contents(of: bench.partial)
        #expect(contents.times.count == 120 && contents.sound.count > 0)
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
        let mayAdd = Broadcaster(false)
        // Not the app's own queue, so that the test decides when photos are waiting.
        let finish = FinishModel(environment: environment, settings: model.settings, camera: model.camera, takes: model.takes,
                                 photosAreBusy: photosAreBusy, banner: model.banner,
                                 saveToPhotos: { _ in if mayAdd.value { return } else { throw PhotosProblem.notAllowed } })
        model.sceneChanged(to: .active)
        finish.appBecameActive()
        defer {
            finish.appWentToBackground()
            model.sceneChanged(to: .background)
        }
        try await eventually(20) { model.takes.library.count == 1 && !model.takes.isLoading && model.takes.status == .idle }
        let take = try #require(model.takes.library.first)
        finish.takeFinished(take)
        #expect(finish.queue.jobs.isEmpty)      // exports are made by hand, unless the settings say otherwise
        model.settings.makesFinishedCopies = true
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

        // It says where it is, and why it isn't in Photos.
        let export = try #require(finish.done.first)
        #expect(finish.done.count == 1 && export.fileName == copy.lastPathComponent && finish.movie(of: export)?.movie == copy)
        await finish.addToPhotos(export)
        #expect(finish.saveProblems[export.id] == .notAllowed && finish.done.first?.isInPhotos == false)
        mayAdd.send(true)
        await finish.addToPhotos(export)
        #expect(finish.saveProblems.isEmpty && finish.done.first?.isInPhotos == true)
        finish.dismiss(export)
        #expect(finish.done.isEmpty && FileManager.default.fileExists(atPath: copy.path))
    }
}
