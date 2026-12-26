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
    private let lumaPipeline: any MTLComputePipelineState
    private let chromaPipeline: any MTLComputePipelineState
    private let sourceCache: CVMetalTextureCache
    private let outputCache: CVMetalTextureCache
    private let buffers: BayerOutputPool
    /// As big as the take, but as wide as an anamorphic one is when stretched. The look is drawn at that size, as in the
    /// preview, so grain and glow stay round. One is enough, because the GPU works through the frames of a queue in order.
    private let look: any MTLTexture
    private var uniforms: FinishUniforms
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

        let library = try GPU.device.makeDefaultLibrary(bundle: .main)
        func pipelineState(_ name: String) throws -> any MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw FinishError.metal("\(name) is missing.") }
            return try GPU.device.makeComputePipelineState(function: function)
        }
        lumaPipeline = try pipelineState("finishLuma")
        chromaPipeline = try pipelineState("finishChroma")

        guard let sourceCache = PreviewTextures.makeCache() else { throw FinishError.metal("There is no memory left.") }
        self.sourceCache = sourceCache
        var made: CVMetalTextureCache?
        let usage = MTLTextureUsage([.shaderRead, .shaderWrite]).rawValue
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, GPU.device, [kCVMetalTextureUsage: usage] as CFDictionary, &made)
        guard let made else { throw FinishError.metal("There is no memory left.") }
        outputCache = made
        buffers = try BayerOutputPool(width: crop.width, height: crop.height,
                                      codec: job.preset == .share ? .hevc10 : .proRes422HQ)

        let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        shape.usage = [.shaderRead, .shaderWrite, .renderTarget]
        shape.storageMode = .private
        guard let look = GPU.device.makeTexture(descriptor: shape) else { throw FinishError.metal("There is no memory left.") }
        self.look = look
        uniforms = FinishUniforms(crop: crop, chromaRows: job.preset == .share ? 2 : 1)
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
        let luma = try plane(0, of: output, .r16Unorm), chroma = try plane(1, of: output, .rg16Unorm)
        try pipeline.encodeLive(commands, luma: source.luma, chroma: source.chroma, output: look, frameIndex: seed + count)
        if let weave {
            let first = firstTime ?? frame.info.ptsSeconds
            firstTime = first
            uniforms.move(by: weave.shift(at: frame.info.ptsSeconds - first))
        }
        guard let encoder = commands.makeComputeCommandEncoder() else { throw FinishError.metal("There is no encoder.") }
        encoder.setBytes(&uniforms, length: MemoryLayout<FinishUniforms>.stride, index: 0)
        encoder.setTexture(look, index: 0)
        run(lumaPipeline, into: luma.texture, encoder)
        run(chromaPipeline, into: chroma.texture, encoder)
        encoder.endEncoding()
        commands.commit()
        count += 1
        if count.isMultiple(of: 60) {
            CVMetalTextureCacheFlush(sourceCache, 0)
            CVMetalTextureCacheFlush(outputCache, 0)
        }
        Self.tag(output)
        return Frame(output: output, commands: commands, source: source,
                     planes: CachedTextures([luma.reference, chroma.reference], of: outputCache))
    }

    /// Waits for the GPU, and returns the finished picture.
    func finish(_ frame: Frame) throws -> CVPixelBuffer {
        frame.wait()
        guard let error = frame.commands.error else { return frame.output }
        // iOS allows no GPU work in the background.
        if (error as? MTLCommandBufferError)?.code == .notPermitted { throw FinishError.interrupted }
        throw FinishError.metal(error.localizedDescription)
    }

    private func run(_ pipeline: any MTLComputePipelineState, into output: any MTLTexture, _ encoder: any MTLComputeCommandEncoder) {
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(output, index: 1)
        // Whole threadgroups, because the Simulator may lack uneven ones. The shaders leave out what lies outside.
        let width = pipeline.threadExecutionWidth
        let height = max(1, min(8, pipeline.maxTotalThreadsPerThreadgroup / width))
        encoder.dispatchThreadgroups(MTLSize(width: (output.width + width - 1) / width,
                                             height: (output.height + height - 1) / height, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
    }

    private func plane(_ index: Int, of buffer: CVPixelBuffer, _ format: MTLPixelFormat) throws
        -> (reference: CVMetalTexture, texture: any MTLTexture) {
        var made: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, outputCache, buffer, nil, format,
                                                  CVPixelBufferGetWidthOfPlane(buffer, index),
                                                  CVPixelBufferGetHeightOfPlane(buffer, index), index, &made)
        guard let made, let texture = CVMetalTextureGetTexture(made) else { throw FinishError.metal("Plane \(index) can’t be written.") }
        return (made, texture)
    }

    /// The same as in the file's settings, so that the encoder converts nothing.
    private static func tag(_ buffer: CVPixelBuffer) {
        let tags: [(CFString, CFString)] = [
            (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
            (kCVImageBufferChromaLocationTopFieldKey, kCVImageBufferChromaLocation_Left),
            (kCVImageBufferChromaLocationBottomFieldKey, kCVImageBufferChromaLocation_Left),
        ]
        for (key, value) in tags { CVBufferSetAttachment(buffer, key, value, .shouldPropagate) }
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
