import CamCore
import Foundation
import Metal
import simd

/// The effects of a LUT look on a photo, the same as `LiveLookPipeline` adds to a frame: mist, halation, vignette,
/// exposure and grain. The glow comes from small pictures of the whole photo, so the strips fit together.
/// `@unchecked Sendable`: the variables are guarded by `lock`, and a `Glow` is only read once it is filled.
final class LiveLookPhoto: @unchecked Sendable {
    private let lock = NSLock()
    /// Kept from the first strip of a photo to the last. Weak, so a photo that is given up halfway doesn't stay in memory.
    private weak var photo: (any MTLTexture)?
    private var glow: LiveLookPasses.Glow?

    /// Encodes the rows into `commandBuffer`. The sizes are checked already.
    func encode(_ commandBuffer: any MTLCommandBuffer, input: any MTLTexture, table: any MTLTexture, cube: CubeUniforms,
                effects: LookEffects, focalLength35: Double, rows: Range<Int>, output: any MTLTexture, seed: UInt32) throws {
        let pipelines = try LiveLookPasses.Pipelines.shared.get()
        // Without grain or glow the shader doesn't read them, but Metal wants something there.
        let noise = effects.grain > 0 ? try LiveLookPasses.sharedNoise.get().texture : input
        var uniforms = LiveLookUniforms(colour: CubeRenderer.linearRec2020, effects: effects, focalLength35: focalLength35,
                                        isFilm: false, width: input.width, frameIndex: Int(seed))
        uniforms.grain *= Float(LiveLookMath.photoGrain(scale: LiveLookMath.grainScale(width: input.width)))
        uniforms.firstRow = UInt32(rows.lowerBound)
        let encoder = try LiveLookPasses.encoder(commandBuffer)
        defer { encoder.endEncoding() }
        let hasGlow = effects.mist > 0 || effects.halation > 0
        let glows = hasGlow ? try glow(of: input, rows: rows, pipelines, uniforms, encoder).result
            : [any MTLTexture](repeating: input, count: 3)
        var cube = cube
        encoder.setBytes(&cube, length: MemoryLayout<CubeUniforms>.stride, index: 1)
        LiveLookPasses.run(pipelines.photo, [input, table, noise] + glows + [output], uniforms, encoder)
    }

    /// The small pictures, made with the first strip.
    private func glow(of input: any MTLTexture, rows: Range<Int>, _ pipelines: LiveLookPasses.Pipelines,
                      _ uniforms: LiveLookUniforms, _ encoder: any MTLComputeCommandEncoder) throws -> LiveLookPasses.Glow {
        let isLast = rows.upperBound == input.height
        let known: LiveLookPasses.Glow? = lock.withLock {
            // A texture may be used again for another photo, so the first strip always starts anew.
            guard rows.lowerBound > 0, photo === input else { return nil }
            defer { if isLast { (photo, glow) = (nil, nil) } }
            return glow
        }
        if let known { return known }

        let made = try LiveLookPasses.Glow(width: input.width, height: input.height)
        made.encode(input, pipelines, uniforms, encoder)
        if !isLast { lock.withLock { (photo, glow) = (input, made) } }
        return made
    }
}
