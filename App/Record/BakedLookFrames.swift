import AVFoundation
import CamCore
import CoreVideo
import Foundation
import Metal
import Synchronization

/// Draws the look into the pictures of a take, for `OwnLogRecorder`: the camera's Log 2 frame, the look, Rec.709 codes.
/// The look never gets simpler during the take. When the GPU can't keep up, `encode` throws `cannotKeepUp` instead.
/// `@unchecked Sendable`: the variables are set in `prepare`, before the first frame, and then only touched on the
/// recorder's queue. The GPU's times are in a lock.
final class BakedLookFrames: TakeFrameMaking, @unchecked Sendable {
    private struct Parts {
        let look: Look
        let pipeline: LiveLookPipeline
        let passes: FinishPasses
        let source: CVMetalTextureCache
        /// The look as linear light. One is enough, because the GPU works through the frames of a queue in order.
        let light: any MTLTexture
        let weave: GateWeave?
        let seed: Int
        /// Of a camera frame.
        let width: Int
        let height: Int
        var colour = FrameColour.appleLog2
    }

    let input = FrameKind.log2YCbCr
    private let luts: LUTFiles
    private let usesEngine: Bool
    private var parts: Parts?
    private var firstTime: Double?
    private var count = 0
    private let pace = Mutex(LookPace(rate: .fps24))

    /// `usesEngine` false: film looks use their LUTs, as in the preview.
    init(luts: LUTFiles, usesEngine: Bool) {
        self.luts = luts
        self.usesEngine = usesEngine
    }

    func prepare(for plan: TakePlan) throws -> TakeFrameFormat {
        guard let look = plan.look, plan.mode.canBakeLook else { throw RecordError.noLook }
        let width = plan.mode.width, height = plan.mode.height
        if usesEngine, look.film != nil { FilmEngine.waitForWarmUpForTakes() }
        // `.finish` keeps the pipeline from simplifying. The engine still gets its fast tables.
        let pipeline = LiveLookPipeline(cube: CubeRenderer(files: luts), film: FilmEngine.makeRenderer(.recording), quality: .finish)
        pipeline.update(LiveLookConditions(focalLength35: Double(plan.stop.rawValue), usesEngine: usesEngine))
        guard let source = PreviewTextures.makeCache() else { throw BayerError.noMemory }
        let passes = try FinishPasses(crop: PixelRect(x: 0, y: 0, width: width, height: height), codec: plan.mode.codec)
        let light = try FinishPasses.makeLook(width: width, height: height)
        try pipeline.prepareLive(width: width, height: height, look: look, colour: .appleLog2)
        // Small enough that counting frames up from it never overflows.
        let id = plan.id.uuid
        let seed = (UInt32(id.0) << 24 | UInt32(id.1) << 16 | UInt32(id.2) << 8 | UInt32(id.3)) % 1_000_000_000
        parts = Parts(look: look, pipeline: pipeline, passes: passes, source: source, light: light,
                      weave: GateWeave(look: look, seed: seed), seed: Int(seed), width: plan.mode.width, height: height)
        pace.withLock { $0 = LookPace(rate: plan.mode.rate) }
        return TakeFrameFormat(width: width, height: height, videoSettings: Self.videoSettings(for: plan))
    }

    /// Rec.709 tags and data rates are those of a finished copy.
    static func videoSettings(for plan: TakePlan) -> [String: Any] {
        let codec = plan.mode.codec
        var settings = FinishWork.settings(codec == .hevc10 ? .share : .master, width: plan.mode.width, height: plan.mode.height,
                                           fps: plan.mode.rate.value)
        settings[AVVideoCodecKey] = codec.avCodec.rawValue
        return settings
    }

    func encode(_ frame: CameraFrame, into output: CVPixelBuffer, commands: any MTLCommandBuffer) throws {
        guard let parts else { throw RecordError.notDeveloped("not prepared") }
        let pace = pace.withLock { $0 }
        guard !pace.isTooSlow else {
            Log.error(.record, "the look is too slow for a take", ["look": parts.look.id, "gpuMs": pace.average])
            throw RecordError.cannotKeepUp
        }
        let frame = frame.withDepthOfItsBuffer()
        let width = CVPixelBufferGetWidth(frame.pixelBuffer), height = CVPixelBufferGetHeight(frame.pixelBuffer)
        guard width == parts.width, height == parts.height else {
            throw RecordError.wrongFrameSize(wanted: "\(parts.width)x\(parts.height)", got: "\(width)x\(height)")
        }
        if frame.colour != parts.colour {
            // Only if iOS tags its Log 2 frames in another way than expected, and then at the first one.
            Log.warning(.record, "the frames aren't tagged as Apple Log 2", ["colour": "\(frame.colour)"])
            try parts.pipeline.prepareLive(width: parts.light.width, height: parts.light.height, look: parts.look, colour: frame.colour)
            self.parts?.colour = frame.colour
        }
        guard let source = PreviewTextures(frame, cache: parts.source) else { throw RecordError.notDeveloped("unknown format") }
        let planes = try parts.passes.planes(of: output)
        try parts.pipeline.encodeLive(commands, luma: source.luma, chroma: source.chroma, output: parts.light,
                                      frameIndex: parts.seed + count)
        let first = firstTime ?? frame.info.ptsSeconds
        firstTime = first
        try parts.passes.encode(commands, look: parts.light, into: planes, shift: parts.weave?.shift(at: frame.info.ptsSeconds - first))
        FinishPasses.tag(output)
        count += 1
        if count.isMultiple(of: 60) { CVMetalTextureCacheFlush(parts.source, 0) }
        let owners = planes.owners
        // Last, because the recorder throws the command buffer away after an error.
        commands.addCompletedHandler { done in
            withExtendedLifetime((source, owners)) {}
            guard done.error == nil else { return }
            self.pace.withLock { $0.add(gpuMilliseconds: (done.gpuEndTime - done.gpuStartTime) * 1000) }
        }
    }
}
