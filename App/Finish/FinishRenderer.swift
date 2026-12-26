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
    private let pipeline: LiveLookPipeline
    private let passes: FinishPasses
    private let sourceCache: CVMetalTextureCache
    private let buffers: BayerOutputPool
    /// As big as the take, but as wide as an anamorphic one is when stretched. The look is drawn at that size, as in the
    /// preview, so grain and glow stay round. One is enough, because the GPU works through the frames of a queue in order.
    private let look: any MTLTexture
    private var count = 0

    /// Takes a while: the look is prepared here. `width` and `height` are those of the take. `weave` is for tests, and
    /// usually comes from the look.
    init(job: FinishJob, plan: TakePlan, width: Int, height: Int, colour: FrameColour, luts: LUTFiles, weave: GateWeave? = nil) throws {
        takeWidth = width
        takeHeight = height
        let width = Anamorphic.width(width, stretchedBy: plan.desqueeze)
        crop = job.framing.rect(width: width, height: height)
        seed = Int(job.seed)
        self.weave = weave ?? GateWeave(look: job.look, seed: job.seed)
        // Its own pipeline and queue, so the preview never waits for a copy.
        pipeline = LiveLookPipeline(cube: CubeRenderer(files: luts), film: FilmEngine.makeRenderer(.finish), quality: .finish)
        pipeline.update(LiveLookConditions(focalLength35: Double(plan.stop.rawValue)))

        guard let sourceCache = PreviewTextures.makeCache() else { throw FinishError.metal("There is no memory left.") }
        self.sourceCache = sourceCache
        let codec: VideoCodec = job.preset == .share ? .hevc10 : .proRes422HQ
        passes = try FinishPasses(crop: crop, codec: codec)
        buffers = try BayerOutputPool(width: crop.width, height: crop.height, codec: codec)

        look = try FinishPasses.makeLook(width: width, height: height)
        try pipeline.prepareLive(width: width, height: height, look: job.look, colour: colour)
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
        try pipeline.encodeLive(commands, luma: source.luma, chroma: source.chroma, output: look, frameIndex: seed + count)
        var shift: (x: Double, y: Double)?
        if let weave {
            let first = firstTime ?? frame.info.ptsSeconds
            firstTime = first
            shift = weave.shift(at: frame.info.ptsSeconds - first)
        }
        try passes.encode(commands, look: look, into: planes, shift: shift)
        commands.commit()
        count += 1
        if count.isMultiple(of: 60) { CVMetalTextureCacheFlush(sourceCache, 0) }
        FinishPasses.tag(output)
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
