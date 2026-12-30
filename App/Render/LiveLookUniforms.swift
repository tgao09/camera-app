import CamCore
import Foundation
import simd

/// What the live look's shaders need for one frame. Same memory as `LiveLookUniforms` in LiveLook.metal.
struct LiveLookUniforms {
    var decode: FrameDecode
    var chromaOffset = SIMD2<Float>(0, 0)
    var blurStep = SIMD2<Float>(0, 0)
    var gain: Float
    var mist: Float
    var halation: Float
    var grain: Float
    var vignette: Float
    var cornerTangent: Float
    var clipsBlack: UInt32
    var grainScale: UInt32
    var grainOffset: SIMD2<UInt32>
    var firstRow: UInt32 = 0
    /// 0...1, the simulated anamorphic lens.
    var anamorphic: Float
    /// The coating's color, and in w how much of it the flares take.
    var flare: SIMD4<Float>
    /// Of a glow's own picture while `liveLookGather` adds the wider one: mist in the first three, halation in w.
    var share = SIMD4<Float>(1, 1, 1, 1)
    var farHalation: Float
    /// Of the light that a film gets, see `FilmTone`.
    var saturation: Float = 1

    init(colour: FrameColour, effects: LookEffects, focalLength35: Double, isFilm: Bool, width: Int, frameIndex: Int) {
        decode = FrameDecode(colour)
        gain = Float(exp2(effects.exposureEV))
        mist = Float(effects.mist * LiveLookMath.mistShare)
        let halation = LiveLookMath.halation(effects.halation)
        self.halation = Float(halation.near)
        farHalation = Float(halation.far)
        grain = Float(effects.grain * LiveLookMath.grainAmplitude)
        vignette = Float(effects.vignette)
        anamorphic = Float(effects.anamorphic)
        let coating = LiveLookMath.coating(hue: effects.flareHue)
        flare = SIMD4(Float(coating.red), Float(coating.green), Float(coating.blue), Float(effects.flareTint))
        cornerTangent = Float(LiveLookMath.cornerTangent(focalLength35: focalLength35))
        clipsBlack = isFilm ? 1 : 0
        grainScale = UInt32(LiveLookMath.grainScale(width: width))
        let offset = LiveLookMath.grainOffset(frameIndex: frameIndex, side: LiveLookPasses.noiseSide)
        grainOffset = SIMD2(UInt32(offset.x), UInt32(offset.y))
    }
}
