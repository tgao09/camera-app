import CamCore
import CoreVideo
import Foundation
import Metal
import simd

/// Turns the frames of one take into finished ones: the look in full quality, then Rec.709 codes.
/// Used by one queue, the one of `FinishWork`.
final class FinishRenderer {
    /// A frame on its way through the GPU.
    struct Frame {
        let output: CVPixelBuffer
        fileprivate let commands: any MTLCommandBuffer
        fileprivate let source: PreviewTextures
        fileprivate let planes: CachedTextures

        /// Until the GPU has let go of it.
        func wait() {
            commands.waitUntilCompleted()
            withExtendedLifetime(self) {}
        }
    }

    /// The finished picture inside the stretched one, so its size is that of the file.
    let crop: PixelRect
    private let takeWidth: Int
    private let takeHeight: Int
    private let seed: Int
    private let weave: GateWeave?
    private var firstTime: Double?
    private let pipeline: LiveLookPipeline?
    /// For a file that stays Log 2: no look, only light.
    private let light: (passes: LiveLookPasses, uniforms: LiveLookUniforms)?
    private let passes: FinishPasses
    private let sourceCache: CVMetalTextureCache
    private let buffers: BayerOutputPool
    /// As big as the take, but as wide as an anamorphic one is when stretched. The look is drawn at that size, as in the
    /// preview, so grain and glow stay round. One is enough, because the GPU works through the frames of a queue in order.
    private let look: (any MTLTexture)?
    private let staysLog: Bool
    private let steadyPlan: SteadyPlan?
    private let straighten: Double
    private var steady: SteadyPasses?
    private var count = 0

    /// Takes a while: the look is prepared here. `width` and `height` are those of the take. `weave` is for tests, and
    /// usually comes from the look.
    init(job: FinishJob, plan: TakePlan, width: Int, height: Int, colour: FrameColour, luts: LUTFiles, weave: GateWeave? = nil,
         steady: SteadyPlan? = nil) throws {
        let straighten = min(max(job.straighten ?? 0, 0), 1)
        self.straighten = straighten
        // Straight lines need the same step, only without movement.
        steadyPlan = steady ?? (straighten > 0 ? SteadyPlan(motions: [], fps: 1, height: 1, crop: (1, 1)) : nil)
        takeWidth = width
        takeHeight = height
        let width = Anamorphic.width(width, stretchedBy: plan.desqueeze)
        crop = job.framing.rect(width: width, height: height)
        seed = Int(job.seed)
        self.weave = job.preset == .log ? nil : weave ?? GateWeave(look: job.look, seed: job.seed)
        guard let sourceCache = PreviewTextures.makeCache() else { throw FinishError.metal("There is no memory left.") }
        self.sourceCache = sourceCache
        let codec = job.preset.codec
        passes = try FinishPasses(crop: crop, codec: codec, staysLog: job.preset == .log)
        buffers = try BayerOutputPool(width: crop.width, height: crop.height, codec: codec)

        if job.preset == .log {
            // Exposure, grain and vignette belong into the grade, so only what a grade can't make is added here: light from the lens and the film.
            let effects = LookEffects(halation: job.look.effects?.halation ?? 0, mist: job.look.effects?.mist ?? 0,
                                      anamorphic: job.look.effects?.anamorphic ?? 0, flareTint: job.look.effects?.flareTint ?? 0,
                                      flareHue: job.look.effects?.flareHue ?? LookSlider.usualFlareHue)
            light = (try LiveLookPasses(width: width, height: height, hasGlow: effects.halation > 0 || effects.mist > 0, hasGrain: false,
                                        hasStreaks: effects.anamorphic > 0),
                     LiveLookUniforms(colour: colour, effects: effects, focalLength35: Double(plan.stop.rawValue), isFilm: false,
                                      width: width, frameIndex: 0))
            pipeline = nil
            look = nil
        } else {
            // Its own pipeline and queue, so the preview never waits for a copy.
            let pipeline = LiveLookPipeline(cube: CubeRenderer(files: luts), film: FilmEngine.makeRenderer(.finish), quality: .finish)
            pipeline.update(LiveLookConditions(focalLength35: Double(plan.stop.rawValue)))
            look = try FinishPasses.makeLook(width: width, height: height)
            try pipeline.prepareLive(width: width, height: height, look: job.look, colour: colour)
            self.pipeline = pipeline
            light = nil
        }
        staysLog = job.preset == .log
    }

    /// Hands one frame to the GPU. Call it for every frame in order, because the grain changes with the count.
    func start(_ frame: CameraFrame) throws -> Frame {
        guard CVPixelBufferGetWidth(frame.pixelBuffer) == takeWidth, CVPixelBufferGetHeight(frame.pixelBuffer) == takeHeight else {
            throw FinishError.reading("The picture changes its size.")
        }
        guard let source = PreviewTextures(frame, cache: sourceCache) else {
            throw FinishError.reading("The picture has an unknown format.")
        }
        guard let commands = GPU.workQueue.makeCommandBuffer() else { throw FinishError.metal("There is no command buffer.") }
        let output = try buffers.next()
        let planes = try passes.planes(of: output)
        var (luma, chroma) = (source.luma, source.chroma)
        if let steadyPlan {
            let steady = try steady ?? SteadyPasses(plan: steadyPlan, straighten: straighten, luma: luma, chroma: chroma)
            self.steady = steady
            try steady.encode(commands, luma: luma, chroma: chroma, index: count)
            (luma, chroma) = (steady.luma, steady.chroma)
        }
        let drawn: any MTLTexture
        if let light {
            drawn = try light.passes.encodeLight(commands, luma: luma, chroma: chroma, uniforms: light.uniforms)
        } else if let pipeline, let look {
            try pipeline.encodeLive(commands, luma: luma, chroma: chroma, output: look, frameIndex: seed + count)
            drawn = look
        } else {
            throw FinishError.metal("There is nothing to draw with.")
        }
        var shift: (x: Double, y: Double)?
        if let weave {
            let first = firstTime ?? frame.info.ptsSeconds
            firstTime = first
            shift = weave.shift(at: frame.info.ptsSeconds - first)
        }
        try passes.encode(commands, look: drawn, into: planes, shift: shift)
        commands.commit()
        count += 1
        if count.isMultiple(of: 60) { CVMetalTextureCacheFlush(sourceCache, 0) }
        if staysLog { BayerDeveloper.tagAsLog2(output) } else { FinishPasses.tag(output) }
        return Frame(output: output, commands: commands, source: source, planes: planes.owners)
    }

    /// Waits for the GPU, and returns the finished picture.
    func finish(_ frame: Frame) throws -> CVPixelBuffer {
        frame.wait()
        guard let error = frame.commands.error else { return frame.output }
        // iOS allows no GPU work in the background.
        if (error as? MTLCommandBufferError)?.code == .notPermitted { throw FinishError.interrupted }
        throw FinishError.metal(error.localizedDescription)
    }
}

/// Same memory as `FinishUniforms` in Finish.metal.
struct FinishUniforms {
    var p3To709: simd_float3x3
    var origin: SIMD2<UInt32>
    var size: SIMD2<UInt32>
    var power: Float
    var softStart: Float
    var chromaRows: UInt32
    var isMoved: UInt32 = 0
    var shift = SIMD2<Float>(0, 0)
    var shrink = Float(1 / GateWeave.zoom)
    var padding: Float = 0

    /// The column vectors of the matrix from linear Rec.2020 to Apple's wide gamut.
    static let rec2020ToWideGamut = FrameDecode(FrameColour(transfer: .appleLog, primaries: .rec2020, matrix: .bt2020,
                                                            isFullRange: false, bitDepth: 10)).toWideGamut

    init(crop: PixelRect, chromaRows: UInt32) {
        func column(_ v: (Double, Double, Double)) -> SIMD3<Float> {
            let answer = CubeLook.p3To709(v)
            return SIMD3(Float(answer.0), Float(answer.1), Float(answer.2))
        }
        p3To709 = simd_float3x3(columns: (column((1, 0, 0)), column((0, 1, 0)), column((0, 0, 1))))
        origin = SIMD2(UInt32(crop.x), UInt32(crop.y))
        size = SIMD2(UInt32(crop.width), UInt32(crop.height))
        power = Float(1 / FinishColour.gamma)
        softStart = Float(FinishColour.softStart)
        self.chromaRows = chromaRows
    }

    /// `shift` in shares of the finished picture.
    mutating func move(by shift: (x: Double, y: Double)) {
        isMoved = 1
        self.shift = SIMD2(Float(shift.x * Double(size.x)), Float(shift.y * Double(size.y)))
    }
}
