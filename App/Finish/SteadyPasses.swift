import CamCore
import CoreVideo
import Metal
import simd

/// Same memory as `SteadyUniforms` in Steady.metal.
private struct SteadyUniforms {
    var turn: SIMD2<Float>
    var move: SIMD2<Float>
    var height: Float
    var chromaOffset: Float
    var straighten: Float
    var padding: Float = 0

    init(_ motion: SteadyMotion, height: Double, chromaOffset: Double, straighten: Double) {
        turn = SIMD2(Float(motion.a), Float(motion.b))
        move = SIMD2(Float(motion.x), Float(motion.y))
        self.height = Float(height)
        self.chromaOffset = Float(chromaOffset)
        self.straighten = Float(straighten * SteadyPlan.mostBend)
    }
}

/// Makes the two planes of a recorded frame stand still, before anything else happens to them. One pair of textures is
/// enough, because the GPU works through the frames of a queue in order.
final class SteadyPasses {
    let luma: any MTLTexture
    let chroma: any MTLTexture
    private let pipeline: any MTLComputePipelineState
    private let plan: SteadyPlan
    private let height: Double
    private let straighten: Double

    /// `straighten` is 0...1.
    init(plan: SteadyPlan, straighten: Double, luma: any MTLTexture, chroma: any MTLTexture) throws {
        self.plan = plan
        self.straighten = straighten
        height = Double(luma.height) / Double(luma.width)
        guard let function = try GPU.device.makeDefaultLibrary(bundle: .main).makeFunction(name: "steadyPlane") else {
            throw FinishError.metal("steadyPlane is missing.")
        }
        pipeline = try GPU.device.makeComputePipelineState(function: function)
        func same(as texture: any MTLTexture, _ format: MTLPixelFormat) throws -> any MTLTexture {
            let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: texture.width, height: texture.height, mipmapped: false)
            shape.usage = [.shaderRead, .shaderWrite]
            shape.storageMode = .private
            guard let made = GPU.device.makeTexture(descriptor: shape) else { throw FinishError.metal("There is no memory left.") }
            return made
        }
        self.luma = try same(as: luma, .r16Unorm)
        self.chroma = try same(as: chroma, .rg16Unorm)
    }

    /// `index` counts the frames of the take. A frame that the first reading didn't see is treated like the one before, and
    /// with an empty plan nothing moves.
    func encode(_ commands: any MTLCommandBuffer, luma: any MTLTexture, chroma: any MTLTexture, index: Int) throws {
        let motion = plan.frames.indices.contains(index) ? plan.frames[index] : plan.frames.last ?? .none
        guard let encoder = commands.makeComputeCommandEncoder() else { throw FinishError.metal("There is no encoder.") }
        encoder.setComputePipelineState(pipeline)
        // Chroma sits on the left one of its two pixels.
        let offset = chroma.width < luma.width ? -0.5 / Double(luma.width) : 0
        for (from, to, offset) in [(luma, self.luma, 0), (chroma, self.chroma, offset)] {
            var uniforms = SteadyUniforms(motion, height: height, chromaOffset: offset, straighten: straighten)
            encoder.setBytes(&uniforms, length: MemoryLayout<SteadyUniforms>.stride, index: 0)
            encoder.setTexture(from, index: 0)
            encoder.setTexture(to, index: 1)
            // Whole threadgroups, because the Simulator may lack uneven ones. The shader leaves out what lies outside.
            let width = pipeline.threadExecutionWidth, height = max(1, min(8, pipeline.maxTotalThreadsPerThreadgroup / width))
            encoder.dispatchThreadgroups(MTLSize(width: (to.width + width - 1) / width, height: (to.height + height - 1) / height, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
        }
        encoder.endEncoding()
    }
}

extension SteadyPicture {
    /// The brightness of a frame, much smaller. nil when its memory has another layout. Only 10-bit planes as the readers of
    /// exports deliver them, where the ten bits sit in the high ones of 16.
    init?(_ buffer: CVPixelBuffer) {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPlaneCount(buffer) == 2, let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return nil }
        let wide = CVPixelBufferGetWidthOfPlane(buffer, 0), high = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let bytes = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        guard wide >= SteadyPicture.width, high >= 64, bytes >= wide * 2 else { return nil }
        let width = SteadyPicture.width, scale = Double(wide) / Double(width), height = Int(Double(high) / scale)
        // Up to four by four samples for one small pixel: enough against stair steps, and quick.
        let taps = min(4, max(1, Int(scale)))
        let columns = (0..<width * taps).map { min(wide - 1, Int((Double($0) + 0.5) * scale / Double(taps))) }
        let values = [Float](unsafeUninitializedCapacity: width * height) { out, count in
            for row in 0..<height {
                for column in 0..<width { out[row * width + column] = 0 }
                for tap in 0..<taps {
                    let line = min(high - 1, Int((Double(row * taps + tap) + 0.5) * scale / Double(taps)))
                    let samples = base.advanced(by: line * bytes).assumingMemoryBound(to: UInt16.self)
                    for index in 0..<width * taps { out[row * width + index / taps] += Float(samples[columns[index]]) }
                }
                let share = 1 / (Float(taps * taps) * 65_535)
                for column in 0..<width { out[row * width + column] *= share }
            }
            count = width * height
        }
        self.init(width: width, height: height, values: values)
    }
}
