import CamCore
import CoreVideo
import Foundation
import Metal

/// The last step on the GPU: the look's linear light becomes the Rec.709 picture of a file. Finished copies use it, and
/// takes with the look in the file. Used by one queue at a time.
final class FinishPasses {
    /// The two planes of a picture that is being written. Keep `owners` until the GPU is done.
    struct Planes {
        fileprivate let luma: any MTLTexture
        fileprivate let chroma: any MTLTexture
        let owners: CachedTextures
    }

    private let lumaPipeline: any MTLComputePipelineState
    private let chromaPipeline: any MTLComputePipelineState
    private let cache: CVMetalTextureCache
    private var uniforms: FinishUniforms
    private var count = 0

    /// `crop` is the part of the look that goes into the file. Takes a while, because the shaders are made here.
    init(crop: PixelRect, codec: VideoCodec, staysLog: Bool = false) throws {
        let library = try GPU.device.makeDefaultLibrary(bundle: .main)
        func pipelineState(_ name: String) throws -> any MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw FinishError.metal("\(name) is missing.") }
            return try GPU.device.makeComputePipelineState(function: function)
        }
        lumaPipeline = try pipelineState(staysLog ? "finishLogLuma" : "finishLuma")
        chromaPipeline = try pipelineState(staysLog ? "finishLogChroma" : "finishChroma")

        var made: CVMetalTextureCache?
        let usage = MTLTextureUsage([.shaderRead, .shaderWrite]).rawValue
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, GPU.device, [kCVMetalTextureUsage: usage] as CFDictionary, &made)
        guard let made else { throw FinishError.metal("There is no memory left.") }
        cache = made
        uniforms = FinishUniforms(crop: crop, chromaRows: codec == .hevc10 ? 2 : 1)
        if staysLog { uniforms.p3To709 = FinishUniforms.rec2020ToWideGamut }
    }

    /// What the look is drawn into.
    static func makeLook(width: Int, height: Int) throws -> any MTLTexture {
        let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        shape.usage = [.shaderRead, .shaderWrite, .renderTarget]
        shape.storageMode = .private
        guard let look = GPU.device.makeTexture(descriptor: shape) else { throw FinishError.metal("There is no memory left.") }
        return look
    }

    /// Ask for them before anything is encoded, because this can fail.
    func planes(of buffer: CVPixelBuffer) throws -> Planes {
        count += 1
        if count.isMultiple(of: 60) { CVMetalTextureCacheFlush(cache, 0) }
        let luma = try plane(0, of: buffer, .r16Unorm), chroma = try plane(1, of: buffer, .rg16Unorm)
        return Planes(luma: luma.texture, chroma: chroma.texture,
                      owners: CachedTextures([luma.reference, chroma.reference], of: cache))
    }

    /// `shift` is where gate weave has moved the picture, in shares of its size.
    func encode(_ commands: any MTLCommandBuffer, look: any MTLTexture, into planes: Planes, shift: (x: Double, y: Double)?) throws {
        if let shift { uniforms.move(by: shift) }
        guard let encoder = commands.makeComputeCommandEncoder() else { throw FinishError.metal("There is no encoder.") }
        encoder.setBytes(&uniforms, length: MemoryLayout<FinishUniforms>.stride, index: 0)
        encoder.setTexture(look, index: 0)
        run(lumaPipeline, into: planes.luma, encoder)
        run(chromaPipeline, into: planes.chroma, encoder)
        encoder.endEncoding()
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
        CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, buffer, nil, format,
                                                  CVPixelBufferGetWidthOfPlane(buffer, index),
                                                  CVPixelBufferGetHeightOfPlane(buffer, index), index, &made)
        guard let made, let texture = CVMetalTextureGetTexture(made) else { throw FinishError.metal("Plane \(index) can’t be written.") }
        return (made, texture)
    }

    /// The same as in the file's settings, so that the encoder converts nothing.
    static func tag(_ buffer: CVPixelBuffer) {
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
