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
    private let glow: Glow?
    private let lens: Lens?
    private let noise: Noise?

    /// What mist and halation need, the same for a frame and a photo. `encode` fills it.
    struct Glow: @unchecked Sendable {      // the textures never change places
        /// Each half as large as the one before. `own` is free again once it has been blurred.
        private let levels: [(own: any MTLTexture, blurred: any MTLTexture)]
        private let rim, rimPartner: any MTLTexture
        private let reach: Float

        /// The size is that of the picture.
        init(width: Int, height: Int) throws {
            let size = LiveLookMath.glowSize(width: width, height: height)
            func texture(_ halvings: Int) throws -> any MTLTexture {
                try LiveLookPasses.texture(width: max(1, size.width >> halvings), height: max(1, size.height >> halvings))
            }
            levels = try LiveLookMath.glowShares.indices.map { (try texture($0), try texture($0)) }
            (rim, rimPartner) = (try texture(2), try texture(2))
            // As wide in every size of the picture.
            reach = Float(min(max(Double(max(size.width, size.height)) * 2 / LiveLookMath.designWidth, 0.5), 2))
        }

        /// For `withGlow` in the shader: the color at the rim of lamps, the light right around them, and that further out.
        var result: [any MTLTexture] { [rim, levels[0].blurred, levels[1].blurred] }

        func encode(_ input: any MTLTexture, _ pipelines: Pipelines, _ uniforms: LiveLookUniforms,
                    _ encoder: any MTLComputeCommandEncoder) {
            var uniforms = uniforms
            /// `to` may be `from`, but not `between`.
            func blur(_ from: any MTLTexture, by between: any MTLTexture, to: any MTLTexture, width: Double = 1) {
                let step = reach * Float(width)
                uniforms.blurStep = SIMD2(step / Float(from.width), 0)
                LiveLookPasses.run(pipelines.blur, [from, between], uniforms, encoder)
                uniforms.blurStep = SIMD2(0, step / Float(from.height))
                LiveLookPasses.run(pipelines.blur, [between, to], uniforms, encoder)
            }
            LiveLookPasses.run(pipelines.rim, [input, rim], uniforms, encoder)
            blur(rim, by: rimPartner, to: rim)
            LiveLookPasses.run(pipelines.bright, [input, rim, levels[0].own], uniforms, encoder)
            for (level, next) in zip(levels, levels.dropFirst()) {
                LiveLookPasses.run(pipelines.halve, [level.own, next.own], uniforms, encoder)
            }
            // The widest first, because each hands its light to the one before it.
            for (index, share) in LiveLookMath.glowShares.enumerated().reversed() {
                let level = levels[index], mist = Float(share.mist)
                uniforms.share = SIMD4(mist, mist, mist, Float(share.halation))
                // The last has no wider one and the first stands alone. Their shares are 1.
                let wider = index + 1 < levels.count ? levels[index + 1].blurred : level.own
                LiveLookPasses.run(pipelines.gather, [level.own, wider, level.blurred], uniforms, encoder)
                blur(level.blurred, by: level.own, to: level.blurred, width: index == 0 ? LiveLookMath.rimWidth : 1)
            }
        }
    }

    /// Everything here is a quarter of the picture. Even the thin line of a flare is a few pixels high there.
    private struct Lens {
        let whole, seen, spare, beam, ridge, soft3, soft4: any MTLTexture
        let rows: [any MTLTexture]

        init(width: Int, height: Int) throws {
            func texture() throws -> any MTLTexture { try LiveLookPasses.texture(width: width, height: height) }
            (whole, seen, spare, beam) = try (texture(), texture(), texture(), texture())
            (ridge, soft3, soft4) = try (texture(), texture(), texture())
            rows = try LiveLookMath.flareSteps.map { _ in try texture() }
        }
    }

    let width: Int
    let height: Int
    let hasGlow: Bool
    var hasGrain: Bool { noise != nil }
    var hasStreaks: Bool { lens != nil }

    /// Takes a while the first time: never on the main thread or for a live frame.
    init(width: Int, height: Int, hasGlow: Bool, hasGrain: Bool, hasStreaks: Bool = false) throws {
        self.width = width
        self.height = height
        self.hasGlow = hasGlow
        pipelines = try Pipelines.shared.get()
        first = try Self.texture(width: width, height: height)
        second = try Self.texture(width: width, height: height)
        glow = try hasGlow ? Glow(width: width, height: height) : nil
        lens = try hasStreaks ? Lens(width: max(1, width / 4), height: max(1, height / 4)) : nil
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
        guard let glow else { return throughGlass(first, into: second, uniforms, encoder) }

        glow.encode(first, pipelines, uniforms, encoder)
        Self.run(pipelines.compose, [first] + glow.result + [second], uniforms, encoder)
        // `first` has been read by now, because the GPU works through an encoder in order.
        return throughGlass(second, into: first, uniforms, encoder)
    }

    /// The flares of a simulated anamorphic lens: a thin line through every lamp, with two dimmer ones beside it.
    private func throughGlass(_ light: any MTLTexture, into output: any MTLTexture, _ uniforms: LiveLookUniforms,
                              _ encoder: any MTLComputeCommandEncoder) -> any MTLTexture {
        guard let lens else { return light }
        /// In quarters of a pixel of a picture 1600 wide, so that every size looks the same.
        func across(_ step: Double) -> SIMD2<Float> { SIMD2(Float(step * 4 / LiveLookMath.lensWidth), 0) }
        func upright(_ step: Double) -> SIMD2<Float> { SIMD2(0, across(step).x * Float(width) / Float(height)) }
        func blur(_ from: any MTLTexture, _ to: any MTLTexture, _ step: SIMD2<Float>) {
            var uniforms = uniforms
            uniforms.blurStep = step
            Self.run(pipelines.blur, [from, to], uniforms, encoder)
        }
        Self.run(pipelines.lensParts, [light, lens.whole, lens.seen], uniforms, encoder)
        for step in [1.0, 2, 4] {
            blur(lens.seen, lens.spare, across(step))
            blur(lens.spare, lens.seen, upright(step))
        }
        // One soft peak along each column, for lamps of any size.
        Self.run(pipelines.lensSource, [lens.whole, lens.seen, lens.beam], uniforms, encoder)
        blur(lens.beam, lens.spare, across(0.5))
        blur(lens.spare, lens.beam, upright(0.5))
        blur(lens.beam, lens.spare, upright(1))
        blur(lens.spare, lens.beam, upright(2.2))
        var inward = uniforms
        inward.blurStep = upright(1)
        Self.run(pipelines.lensRidge, [lens.beam, lens.ridge], inward, encoder)

        blur(lens.ridge, lens.spare, across(0.4))
        blur(lens.spare, lens.ridge, across(1))
        var from = lens.ridge
        for (row, step) in zip(lens.rows, LiveLookMath.flareSteps) {
            blur(from, row, across(step))
            from = row
        }
        // Far from their lamps, the lines of a chandelier melt into one.
        blur(lens.rows[2], lens.soft3, upright(1.5))
        blur(lens.rows[3], lens.soft4, upright(2.2))
        Self.run(pipelines.lensJoin, [light] + lens.rows + [lens.soft3, lens.soft4, output], uniforms, encoder)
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
        let lensParts, lensSource, lensRidge, lensJoin, decode, rim, bright, halve, gather, blur, compose, grain, photo: any MTLComputePipelineState

        static let shared = Result { try Pipelines() }

        private init() throws {
            let library = try GPU.device.makeDefaultLibrary(bundle: .main)
            func pipeline(_ name: String) throws -> any MTLComputePipelineState {
                guard let function = library.makeFunction(name: name) else { throw LiveLookError.metal("\(name) is missing") }
                return try GPU.device.makeComputePipelineState(function: function)
            }
            decode = try pipeline("liveLookDecode")
            lensParts = try pipeline("liveLookLensParts")
            lensSource = try pipeline("liveLookLensSource")
            lensRidge = try pipeline("liveLookLensRidge")
            lensJoin = try pipeline("liveLookLensJoin")
            rim = try pipeline("liveLookRim")
            bright = try pipeline("liveLookBright")
            halve = try pipeline("liveLookHalve")
            gather = try pipeline("liveLookGather")
            blur = try pipeline("liveLookBlur")
            compose = try pipeline("liveLookCompose")
            grain = try pipeline("liveLookGrain")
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
