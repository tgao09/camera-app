import CamCore
import Foundation
import Metal

/// The app's own steps before and after a look: decode, mist, halation, vignette and grain. It owns the textures in
/// between. They serve every frame in flight, because the GPU works through the frames of one queue in order.
/// `@unchecked Sendable`: nothing changes after `init`.
final class LiveLookPasses: @unchecked Sendable {
    static let noiseSide = 512

    private let pipelines: Pipelines
    /// As big as the picture. `encodeLight` fills one, and then the other is free for a LUT's result.
    private let first: any MTLTexture
    private let second: any MTLTexture
    /// A half, a quarter, an eighth and a sixteenth, each with a partner for the first half of its blur.
    private let glows: [(any MTLTexture, any MTLTexture)]
    /// A quarter of the picture, twice. Streaks are soft, and wide ones need few taps there.
    private let streaks: (any MTLTexture, any MTLTexture)?
    private let noise: Noise?

    let width: Int
    let height: Int
    let hasGlow: Bool
    var hasGrain: Bool { noise != nil }
    var hasStreaks: Bool { streaks != nil }

    /// Takes a while the first time: never on the main thread or for a live frame.
    init(width: Int, height: Int, hasGlow: Bool, hasGrain: Bool, hasStreaks: Bool = false) throws {
        self.width = width
        self.height = height
        self.hasGlow = hasGlow
        pipelines = try Pipelines.shared.get()
        first = try Self.texture(width: width, height: height)
        second = try Self.texture(width: width, height: height)
        glows = try hasGlow ? (1...4).map { level in
            let width = max(1, width >> level), height = max(1, height >> level)
            return (try Self.texture(width: width, height: height), try Self.texture(width: width, height: height))
        } : []
        let small = (width: max(1, width / 4), height: max(1, height / 4))
        streaks = try hasStreaks ? (Self.texture(width: small.width, height: small.height), Self.texture(width: small.width, height: small.height)) : nil
        noise = hasGrain ? try Self.sharedNoise.get() : nil
    }

    // MARK: Encoding

    /// The frame as linear Rec.2020 with everything that happens before the film or the LUT.
    func encodeLight(_ commandBuffer: any MTLCommandBuffer, luma: any MTLTexture, chroma: any MTLTexture,
                     uniforms: LiveLookUniforms) throws -> any MTLTexture {
        let encoder = try Self.encoder(commandBuffer)
        defer { encoder.endEncoding() }
        var uniforms = uniforms
        // Chroma sits on the left one of its two pixels, not between them.
        uniforms.chromaOffset.x = chroma.width < luma.width ? 0.5 / Float(luma.width) : 0
        Self.run(pipelines.decode, [luma, chroma, first], uniforms, encoder)
        guard hasGlow else { return streaked(first, into: second, uniforms, encoder) }

        var source = first
        for (index, (glow, _)) in glows.enumerated() {
            Self.run(index == 0 ? pipelines.bright : pipelines.halve, [source, glow], uniforms, encoder)
            source = glow
        }
        // As wide on a 4K copy as in the smaller preview.
        let reach = Float(min(max(Double(width) / LiveLookMath.designWidth, 0.5), 2))
        Self.blur(glows, pipelines, reach: reach, uniforms, encoder)
        Self.run(pipelines.compose, [first] + glows.map(\.0) + [second], uniforms, encoder)
        // `first` has been read by now, because the GPU works through an encoder in order.
        return streaked(second, into: first, uniforms, encoder)
    }

    /// The long horizontal streaks that lamps get from an anamorphic lens. Four blurs, each three times as wide as the last.
    private func streaked(_ light: any MTLTexture, into output: any MTLTexture, _ uniforms: LiveLookUniforms,
                          _ encoder: any MTLComputeCommandEncoder) -> any MTLTexture {
        guard let streaks else { return light }
        var uniforms = uniforms, (from, to) = streaks
        Self.run(pipelines.streakBright, [light, from], uniforms, encoder)
        for step in [1.0, 3, 9, 27] {
            uniforms.blurStep = SIMD2(Float(step * Double(width) / LiveLookMath.designWidth) / Float(from.width), 0)
            Self.run(pipelines.blur, [from, to], uniforms, encoder)
            swap(&from, &to)
        }
        Self.run(pipelines.streak, [light, from, output], uniforms, encoder)
        return output
    }

    /// A place for a LUT's result before the grain. `light` is what `encodeLight` returned, if it ran.
    func scratch(besides light: (any MTLTexture)?) -> any MTLTexture { light === first ? second : first }

    func encodeGrain(_ commandBuffer: any MTLCommandBuffer, input: any MTLTexture, output: any MTLTexture,
                     uniforms: LiveLookUniforms) throws {
        guard let noise else { return }
        let encoder = try Self.encoder(commandBuffer)
        Self.run(pipelines.grain, [input, noise.texture, output], uniforms, encoder)
        encoder.endEncoding()
    }

    /// After all halvings, because each level is made from the unblurred one above it.
    static func blur(_ glows: [(any MTLTexture, any MTLTexture)], _ pipelines: Pipelines, reach: Float,
                     _ uniforms: LiveLookUniforms, _ encoder: any MTLComputeCommandEncoder) {
        var uniforms = uniforms
        for (glow, partner) in glows {
            uniforms.blurStep = SIMD2(reach / Float(glow.width), 0)
            Self.run(pipelines.blur, [glow, partner], uniforms, encoder)
            uniforms.blurStep = SIMD2(0, reach / Float(glow.height))
            Self.run(pipelines.blur, [partner, glow], uniforms, encoder)
        }
    }

    static func encoder(_ commandBuffer: any MTLCommandBuffer) throws -> any MTLComputeCommandEncoder {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { throw LiveLookError.metal("no encoder") }
        return encoder
    }

    /// The last texture is the output and sets the size.
    static func run(_ pipeline: any MTLComputePipelineState, _ textures: [any MTLTexture], _ uniforms: LiveLookUniforms,
                    _ encoder: any MTLComputeCommandEncoder) {
        guard let output = textures.last else { return }
        var uniforms = uniforms
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(&uniforms, length: MemoryLayout<LiveLookUniforms>.stride, index: 0)
        for (index, texture) in textures.enumerated() { encoder.setTexture(texture, index: index) }
        // Whole threadgroups, because the Simulator may lack uneven ones. The shaders leave out what lies outside.
        let width = pipeline.threadExecutionWidth
        let height = max(1, min(8, pipeline.maxTotalThreadsPerThreadgroup / width))
        encoder.dispatchThreadgroups(MTLSize(width: (output.width + width - 1) / width,
                                             height: (output.height + height - 1) / height, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
    }

    // MARK: Pieces

    struct Pipelines: @unchecked Sendable {     // never changes, and pipelines may be used from any thread
        let streakBright, streak, decode, bright, halve, blur, compose, grain, photoBright, photo: any MTLComputePipelineState

        static let shared = Result { try Pipelines() }

        private init() throws {
            let library = try GPU.device.makeDefaultLibrary(bundle: .main)
            func pipeline(_ name: String) throws -> any MTLComputePipelineState {
                guard let function = library.makeFunction(name: name) else { throw LiveLookError.metal("\(name) is missing") }
                return try GPU.device.makeComputePipelineState(function: function)
            }
            decode = try pipeline("liveLookDecode")
            streakBright = try pipeline("liveLookStreakBright")
            streak = try pipeline("liveLookStreak")
            bright = try pipeline("liveLookBright")
            halve = try pipeline("liveLookHalve")
            blur = try pipeline("liveLookBlur")
            compose = try pipeline("liveLookCompose")
            grain = try pipeline("liveLookGrain")
            photoBright = try pipeline("liveLookPhotoBright")
            photo = try pipeline("liveLookPhoto")
        }
    }

    static func texture(width: Int, height: Int) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height,
                                                                  mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = GPU.device.makeTexture(descriptor: descriptor) else { throw LiveLookError.metal("no memory") }
        return texture
    }

    struct Noise: @unchecked Sendable { let texture: any MTLTexture }       // only read once it is filled

    static let sharedNoise = Result<Noise, any Error> {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Snorm, width: noiseSide, height: noiseSide,
                                                                  mipmapped: false)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = GPU.device.makeTexture(descriptor: descriptor) else { throw LiveLookError.metal("no memory") }
        let values = LiveLookMath.blueNoise(side: noiseSide).map { Int8(($0 * 127).rounded()) }
        texture.replace(region: MTLRegionMake2D(0, 0, noiseSide, noiseSide), mipmapLevel: 0, withBytes: values,
                        bytesPerRow: noiseSide)
        return Noise(texture: texture)
    }
}
