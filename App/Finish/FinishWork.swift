import AVFoundation
import CamCore
import Foundation
import VideoToolbox

/// Everything one copy needs to know.
struct FinishOrder: Sendable {
    var job: FinishJob
    var movie: URL
    var plan: TakePlan
    /// The copy has this hidden name until it is complete.
    var partial: URL
    var luts: LUTFiles
    var usualPixelsPerSecond: Double?
    var freeBytes: @Sendable () -> Int64?
}

/// What a take's file says about itself.
/// `@unchecked Sendable`: never changes, and after loading only the queue of `FinishWork` uses the tracks.
struct FinishSource: @unchecked Sendable {
    let asset: AVURLAsset
    let video: AVAssetTrack
    let sound: [(track: AVAssetTrack, format: CMFormatDescription?)]
    let range: CMTimeRange
    let fps: Double
    let timeScale: CMTimeScale
    let transform: CGAffineTransform

    static func open(_ movie: URL) async throws -> FinishSource {
        let asset = AVURLAsset(url: movie)
        do {
            guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw FinishError.noPicture }
            var sound: [(track: AVAssetTrack, format: CMFormatDescription?)] = []
            for track in try await asset.loadTracks(withMediaType: .audio) {
                sound.append((track, try await track.load(.formatDescriptions).first))
            }
            let (range, fps, timeScale, transform) = try await video.load(
                .timeRange, .nominalFrameRate, .naturalTimeScale, .preferredTransform)
            guard range.duration.isNumeric, range.duration > .zero else { throw FinishError.noPicture }
            return FinishSource(asset: asset, video: video, sound: sound, range: range, fps: Double(fps),
                                timeScale: timeScale, transform: transform)
        } catch let error as FinishError {
            throw error
        } catch {
            throw FinishError.reading(error)
        }
    }
}

/// The reader doesn't take these settings for this track.
private struct SettingsRefused: Error {}

/// Makes one finished copy from start to end: read, look, Rec.709, write. The take itself is only read.
enum FinishWork {
    /// Its own queue, because the work waits for the GPU and the encoder all the time.
    private static let queue = DispatchQueue(label: "procam.finish", qos: .utility)

    /// Leaves a complete file at `order.partial`, or none and throws. `report` comes about four times a second, on any queue.
    static func make(_ order: FinishOrder, gate: FinishGate,
                     report: @escaping @Sendable (FinishProgress) -> Void) async throws -> FinishProgress {
        let source = try await FinishSource.open(order.movie)
        return try await withCheckedThrowingContinuation { done in
            queue.async {
                done.resume(with: Result {
                    let copy = FinishCopy(order, source, gate, report)
                    do { return try copy.run() } catch {
                        copy.cleanUp()
                        // Whatever broke while the app was being left broke because of that.
                        if gate.isCancelled { throw FinishError.cancelled }
                        throw error
                    }
                })
            }
        }
    }
}

extension FinishWork {
    /// For the writer. Takes with the look in the file use them too.
    static func settings(_ preset: FinishPreset, width: Int, height: Int, fps: Double) -> [String: Any] {
        var settings: [String: Any] = [
            AVVideoCodecKey: preset.codec.avCodec.rawValue,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        // With ordinary color properties the encoder would convert a Log picture. Its tags come from the frames.
        if preset == .log { settings[AVVideoColorPropertiesKey] = nil }
        if preset == .share {
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
                AVVideoAverageBitRateKey: FinishPreset.hevcBitsPerSecond(width: width, height: height, fps: fps),
                AVVideoExpectedSourceFrameRateKey: Int(fps.rounded(.up)),
            ] as [String: Any]
        }
        return settings
    }
}

/// The work of one copy. It stays on the queue of `FinishWork`.
private final class FinishCopy {
    private let order: FinishOrder
    private let source: FinishSource
    private let gate: FinishGate
    private let report: @Sendable (FinishProgress) -> Void
    private let codec: VideoCodec

    private var readers: [AVAssetReader] = []
    private var writer: AVAssetWriter?
    private var sound: [FinishSound] = []
    private var inFlight: [(frame: FinishRenderer.Frame, time: CMTime)] = []
    private var progress = FinishProgress(totalFrames: 0, pixelsPerFrame: 0)
    private var paused = Duration.zero
    private var steady: (motions: [SteadyMotion], losses: Int, restarts: Int, fps: Double)?
    private var steadyProblem: String?

    /// Two frames keep the GPU busy while the encoder takes the one before.
    private static let framesInFlight = 2
    private static let patience = Duration.seconds(30)

    init(_ order: FinishOrder, _ source: FinishSource, _ gate: FinishGate, _ report: @escaping @Sendable (FinishProgress) -> Void) {
        self.order = order
        self.source = source
        self.gate = gate
        self.report = report
        codec = order.job.preset.codec
    }

    func run() throws -> FinishProgress {
        try? FileManager.default.removeItem(at: order.partial)      // from a run that ended with the app
        _ = try gate.pass()
        if order.job.holdsStill == true { try measure() }
        let frames = try readPicture()
        let began = ContinuousClock.now
        var lastReport = began
        var renderer: FinishRenderer?
        var input: AVAssetWriterInputPixelBufferAdaptor?

        // Every round has its own pool, or thousands of frames would pile up until the end.
        while try autoreleasepool(invoking: { () throws -> Bool in
            paused += try gate.pass()
            guard let sample = frames.copyNextSampleBuffer() else { return false }
            guard let buffer = sample.imageBuffer else { return true }
            let frame = self.frame(sample, buffer)
            if renderer == nil {
                (renderer, input) = try open(with: frame)
            }
            guard let renderer, let input else { return false }
            inFlight.append((try renderer.start(frame), sample.presentationTimeStamp))
            if inFlight.count >= Self.framesInFlight { try writeOldest(from: renderer, to: input) }

            let now = ContinuousClock.now
            progress.workedSeconds = (now - began - paused) / .seconds(1)
            if now - lastReport > .milliseconds(250) {
                lastReport = now
                report(progress)
            }
            return true
        }) {}

        guard let reader = readers.first, reader.status == .completed else { throw unreadable(readers.first?.error) }
        guard let renderer, let input else { throw order.plan.mode.isRAW ? FinishError.rawNotReadable : .noPicture }
        while !inFlight.isEmpty { try writeOldest(from: renderer, to: input) }
        try close(input.assetWriterInput)
        // iOS may refuse the GPU in the background without an error, and then the file isn't to be trusted.
        if gate.isCancelled { throw FinishError.cancelled }
        progress.workedSeconds = (ContinuousClock.now - began - paused) / .seconds(1)
        return progress
    }

    /// After an error. The GPU may still be writing into frames, so it goes first.
    func cleanUp() {
        for (frame, _) in inFlight { frame.wait() }
        inFlight = []
        for reader in readers where reader.status == .reading { reader.cancelReading() }
        if let writer, writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: order.partial)
    }

    // MARK: Standing still

    /// Reads the take once, only to see how the picture moves.
    private func measure() throws {
        let frames = try readPicture(), began = ContinuousClock.now
        let fps = source.fps > 0 ? source.fps : order.plan.mode.rate.value
        var tracker = SteadyTracker(), motions: [SteadyMotion] = [], lastReport = began
        var progress = FinishProgress(totalFrames: Int((source.range.duration.seconds * fps).rounded()), pixelsPerFrame: 0)
        progress.isMeasuring = true
        while try autoreleasepool(invoking: { () throws -> Bool in
            _ = try gate.pass()
            guard let sample = frames.copyNextSampleBuffer() else { return false }
            guard let buffer = sample.imageBuffer else { return true }
            // What would stop the export shows now, not after a long first reading.
            if motions.isEmpty { try check(buffer, fps: fps) }
            guard let picture = SteadyPicture(buffer) else { throw FinishError.reading("The picture has an unknown format.") }
            motions.append(tracker.follow(picture))
            progress.frames = motions.count
            let now = ContinuousClock.now
            if now - lastReport > .milliseconds(250) {
                lastReport = now
                report(progress)
            }
            return true
        }) {}
        guard let reader = readers.first, reader.status == .completed else { throw unreadable(readers.first?.error) }
        readers = []
        steady = (motions, tracker.losses, tracker.restarts, fps)
        Log.info(.finish, "picture followed", ["frames": motions.count, "losses": tracker.losses, "restarts": tracker.restarts,
                                               "seconds": (ContinuousClock.now - began) / .seconds(1)])
    }

    private func steadyPlan(width: Int, height: Int) -> SteadyPlan? {
        guard let steady, !steady.motions.isEmpty else { return nil }
        // An old take from an anamorphic lens is stretched before it is cropped, so the crop counts in shares.
        let stretched = Anamorphic.width(width, stretchedBy: order.plan.desqueeze), wide = Double(width)
        let crop = order.job.framing.rect(width: stretched, height: height)
        let plan = SteadyPlan(motions: steady.motions, fps: steady.fps, height: Double(height) / wide,
                              crop: (Double(crop.width) / Double(stretched), Double(crop.height) / wide))
        Log.info(.finish, "steady plan", ["zoom": plan.zoom, "still": plan.isStill])
        steadyProblem = plan.problem(losses: steady.losses, restarts: steady.restarts)
        return plan
    }

    // MARK: Reading

    /// In the format of the take, so that nothing is converted on the way.
    private func readPicture() throws -> AVAssetReaderTrackOutput {
        let format = order.plan.mode.codec == .hevc10 ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
        var settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: format,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: String](),
            // Or iOS may turn the Log picture into an ordinary one before we get it.
            AVVideoAllowWideColorKey: true,
        ]
        do {
            return try read(source.video, settings: settings)
        } catch is ObjCError {
            settings[AVVideoAllowWideColorKey] = nil
            do { return try read(source.video, settings: settings) } catch { throw unreadable(error) }
        } catch {
            throw unreadable(error)
        }
    }

    /// One reader per track. Outputs of the same reader wait for each other.
    private func read(_ track: AVAssetTrack, settings: [String: Any]?) throws -> AVAssetReaderTrackOutput {
        let reader = try AVAssetReader(asset: source.asset)
        let output = try ObjC.catching("reader output") { AVAssetReaderTrackOutput(track: track, outputSettings: settings) }
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw SettingsRefused() }
        try ObjC.catching("add reader output") { reader.add(output) }
        guard try ObjC.catching("startReading", { reader.startReading() }) else {
            throw reader.error ?? FinishError.reading(nil)
        }
        readers.append(reader)
        return output
    }

    /// iOS may not be able to develop ProRes RAW at all. That shows before the first frame. A broken file also fails there,
    /// so only errors about the format count.
    private func unreadable(_ error: (any Error)?) -> FinishError {
        if order.plan.mode.isRAW, writer == nil {
            Log.warning(.finish, "RAW take not read", ["error": "\(String(describing: error))"])
            let code = (error as? AVError)?.code
            let formats: [AVError.Code] = [.decoderNotFound, .operationNotSupportedForAsset, .unsupportedOutputSettings]
            if error is SettingsRefused || error is ObjCError || code.map(formats.contains) == true { return .rawNotReadable }
        }
        if error is SettingsRefused { return .reading(nil) }
        return error as? FinishError ?? .reading(error)
    }

    private func frame(_ sample: CMSampleBuffer, _ buffer: CVPixelBuffer) -> CameraFrame {
        let info = FrameInfo(ptsSeconds: sample.presentationTimeStamp.seconds, lens: order.plan.stop.lens, iso: 0,
                             shutterSeconds: 0, aperture: 0, infoIsFromFrame: false)
        var colour = FrameColour(tagsOf: buffer, missing: .appleLog2)
        // A Log file is one even if its frames don't name their curve: the app wrote it. Other tags alone would mislead.
        if !order.plan.mode.isRAW, !FrameColour.hasCurve(buffer) { colour = .appleLog2 }
        return CameraFrame(sampleBuffer: sample, pixelBuffer: buffer, kind: .log2YCbCr, colour: colour, info: info)
    }

    // MARK: Writing

    /// Whether the export can work at all.
    private func check(_ buffer: CVPixelBuffer, fps: Double) throws {
        // A developed RAW frame that doesn't say what its numbers mean would only give wrong colors.
        if order.plan.mode.isRAW, !FrameColour.hasTags(buffer) { throw FinishError.rawNotReadable }
        let crop = order.job.framing.rect(width: Anamorphic.width(CVPixelBufferGetWidth(buffer), stretchedBy: order.plan.desqueeze),
                                          height: CVPixelBufferGetHeight(buffer))
        let bytes = order.job.preset.estimatedBytes(width: crop.width, height: crop.height, fps: fps, seconds: source.range.duration.seconds)
        // Afterwards there must still be room for a take in the app's folder.
        if let free = order.freeBytes(), free < bytes + RecordGate.diskStartBytes { throw FinishError.noSpace }
    }

    /// The first frame says how large the picture is and how to read its colors.
    private func open(with frame: CameraFrame) throws -> (FinishRenderer, AVAssetWriterInputPixelBufferAdaptor) {
        let fps = source.fps > 0 ? source.fps : order.plan.mode.rate.value
        try check(frame.pixelBuffer, fps: fps)
        if !order.plan.mode.isRAW, frame.colour != .appleLog2 {
            Log.warning(.finish, "the take isn't read as Apple Log 2", ["colour": "\(frame.colour)"])
        }
        let wide = CVPixelBufferGetWidth(frame.pixelBuffer), high = CVPixelBufferGetHeight(frame.pixelBuffer)
        let renderer = try FinishRenderer(job: order.job, plan: order.plan, width: wide, height: high, colour: frame.colour,
                                          luts: order.luts, steady: steadyPlan(width: wide, height: high))
        let width = renderer.crop.width, height = renderer.crop.height
        progress = FinishProgress(totalFrames: Int((source.range.duration.seconds * fps).rounded()),
                                  pixelsPerFrame: width * height, usualPixelsPerSecond: order.usualPixelsPerSecond)
        progress.steadyProblem = steadyProblem
        report(progress)

        let writer = try AVAssetWriter(outputURL: order.partial, fileType: .mov)
        let settings = FinishWork.settings(order.job.preset, width: width, height: height, fps: fps)
        let video = try ObjC.catching("finished picture") { AVAssetWriterInput(mediaType: .video, outputSettings: settings) }
        video.expectsMediaDataInRealTime = false
        if source.timeScale > 0 { try ObjC.catching("mediaTimeScale") { video.mediaTimeScale = source.timeScale } }
        let turn = TrackRotation(degrees: atan2(source.transform.b, source.transform.a) * 180 / .pi, width: width, height: height)
        video.transform = CGAffineTransform(a: turn.a, b: turn.b, c: turn.c, d: turn.d, tx: turn.tx, ty: turn.ty)
        let input = try ObjC.catching("finished picture adaptor") {
            AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        }
        try add(video, to: writer)
        for (track, format) in source.sound {
            let input = try ObjC.catching("finished sound") {
                AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
            }
            input.expectsMediaDataInRealTime = false
            try add(input, to: writer)
            do { sound.append(FinishSound(output: try read(track, settings: nil), input: input)) } catch {
                throw FinishError.reading(error)
            }
        }
        guard try ObjC.catching("startWriting", { writer.startWriting() }) else { throw FinishError.writing(writer.error) }
        self.writer = writer
        try ObjC.catching("startSession") { writer.startSession(atSourceTime: source.range.start) }
        Log.info(.finish, "copy started", ["preset": order.job.preset.rawValue, "size": "\(width)x\(height)",
                                           "look": order.job.look.id, "colour": "\(frame.colour)",
                                           "frames": progress.totalFrames, "soundTracks": sound.count])
        return (renderer, input)
    }

    private func add(_ input: AVAssetWriterInput, to writer: AVAssetWriter) throws {
        guard writer.canAdd(input) else { throw FinishError.writing(writer.error) }
        try ObjC.catching("add input") { writer.add(input) }
    }

    private func writeOldest(from renderer: FinishRenderer, to input: AVAssetWriterInputPixelBufferAdaptor) throws {
        let (frame, time) = inFlight[0]
        let buffer = try renderer.finish(frame)
        inFlight.removeFirst()
        try waitUntilReady(input.assetWriterInput, soundUntil: time + CMTime(seconds: 1, preferredTimescale: 600))
        guard try ObjC.catching("append finished frame", { input.append(buffer, withPresentationTime: time) }) else {
            throw FinishError.writing(writer?.error)
        }
        progress.frames += 1
    }

    /// The writer wants picture and sound of the same moment, so the sound goes along. nil = all that is left of it.
    private func waitUntilReady(_ input: AVAssetWriterInput, soundUntil limit: CMTime?) throws {
        try feedSound(until: limit)
        let began = ContinuousClock.now
        try wait {
            if input.isReadyForMoreMediaData { return true }
            // After a second the writer gets whatever sound it takes, in case it wants more than we think.
            let isLong = ContinuousClock.now - began > .seconds(1)
            try feedSound(until: isLong ? nil : limit.map { $0 + CMTime(seconds: 2, preferredTimescale: 600) })
            return input.isReadyForMoreMediaData
        }
    }

    private func wait(until isDone: () throws -> Bool) throws {
        let end = ContinuousClock.now + Self.patience
        while try !isDone() {
            guard !gate.isCancelled else { throw FinishError.cancelled }
            guard writer?.status == .writing else { throw FinishError.writing(writer?.error) }
            guard ContinuousClock.now < end else {
                Log.error(.finish, "the writer takes nothing more", [
                    "frames": progress.frames, "totalFrames": progress.totalFrames, "sound": "\(sound.map(\.state))"])
                throw FinishError.stuck
            }
            usleep(500)
        }
    }

    private func feedSound(until limit: CMTime?) throws {
        for track in sound where try !track.feed(until: limit) { throw FinishError.writing(writer?.error) }
    }

    private func close(_ video: AVAssetWriterInput) throws {
        guard let writer else { throw FinishError.noPicture }
        try ObjC.catching("markAsFinished") { video.markAsFinished() }
        try wait {
            try feedSound(until: nil)
            return sound.allSatisfy(\.isComplete)
        }
        // Without its sound the copy would only look complete.
        if let broken = readers.first(where: { $0.status != .completed }) { throw unreadable(broken.error) }
        try ObjC.catching("endSession") { writer.endSession(atSourceTime: source.range.end) }
        let done = DispatchSemaphore(value: 0)
        try ObjC.catching("finishWriting") { writer.finishWriting { done.signal() } }
        guard done.wait(timeout: .now() + 60) == .success else { throw FinishError.stuck }
        guard writer.status == .completed else { throw FinishError.writing(writer.error) }
    }
}

/// One sound track on its way into the copy, as it is.
private final class FinishSound {
    private let output: AVAssetReaderTrackOutput
    private let input: AVAssetWriterInput
    private var waiting: CMSampleBuffer?
    private(set) var isComplete = false
    /// For the report.
    var state: String {
        "ready \(input.isReadyForMoreMediaData), complete \(isComplete), next \(waiting?.presentationTimeStamp.seconds ?? -1)"
    }

    init(output: AVAssetReaderTrackOutput, input: AVAssetWriterInput) {
        self.output = output
        self.input = input
    }

    /// Where a track ends, the reader hands out empty buffers without a time, which counts as later than any limit. One of
    /// them, kept for later, held the sound open for good.
    private func nextPiece() -> CMSampleBuffer? {
        if let waiting { return waiting }
        while let next = output.copyNextSampleBuffer() {
            if next.numSamples > 0, next.presentationTimeStamp.isNumeric { return next }
        }
        return nil
    }

    /// Hands over what the writer takes right now, up to `limit`. False: an append failed.
    func feed(until limit: CMTime?) throws -> Bool {
        while !isComplete {
            guard let next = nextPiece() else {
                // At once, also while the input is full: until the writer knows, it holds the picture back and waits for sound.
                isComplete = true
                try ObjC.catching("markAsFinished") { input.markAsFinished() }
                return true
            }
            waiting = next
            if let limit, next.presentationTimeStamp > limit { return true }
            guard input.isReadyForMoreMediaData else { return true }
            waiting = nil
            guard try ObjC.catching("append finished sound", { input.append(next) }) else { return false }
        }
        return true
    }
}
