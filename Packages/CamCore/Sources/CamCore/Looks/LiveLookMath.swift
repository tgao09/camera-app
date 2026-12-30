import Foundation

/// The numbers behind the app's own mist, halation, vignette and grain, as the reference for LiveLook.metal.
public enum LiveLookMath {
    /// Light above these levels glows. 1.0 is 100% reflectance.
    public static let mistStart = 1.0, halationStart = 2.0
    /// What the full mist slider moves from a highlight into its glow, and what halation 1 adds in red.
    public static let mistShare = 0.35, halationShare = 0.12
    /// Of the whole signal range, in the mid-tones at grain 1.
    public static let grainAmplitude = 0.02
    /// Pictures of this width get one noise value per pixel, and glow as wide as the blur was designed for.
    public static let designWidth = 1920.0

    /// The simulated anamorphic lens at its full setting: how far the picture bends, which share of a lamp's strength its
    /// flare gets, and how strong the two lines beside it are.
    public static let bend = 0.09, flareShare = 0.075, secondShare = 0.22
    /// How wide a flare is spread, in quarters of a pixel row 1600 wide.
    public static let flareSteps = [3.0, 8, 20, 44]
    public static let lensWidth = 1600.0

    /// How much of a flare light makes. Diffuse white is 0.9 and makes almost none. A lamp that clips at 2 makes 12, and
    /// what lies above grows slowly. Without a step, so a lamp that is dimmed up slowly gets its flare slowly.
    public static func flareStrength(_ level: Double) -> Double {
        let t = log2(max(level, 1e-6) * 2) / 2, rise = min(max(t, 0), 1)
        return 12 * rise * rise * rise * rise * (1 + 0.6 * log2(1 + max(t - 1, 0) * 2))
    }

    /// The color a lens coating gives to flares, as linear light. `hue` runs once around the color wheel from red.
    public static func coating(hue: Double) -> (red: Double, green: Double, blue: Double) {
        func channel(_ offset: Double) -> Double {
            let place = ((hue * 6 + offset).truncatingRemainder(dividingBy: 6) + 6).truncatingRemainder(dividingBy: 6)
            return 1 - 0.88 * max(0, min(place, 4 - place, 1))
        }
        return (channel(5), channel(3), channel(1))
    }

    /// Where the lens takes the light for a place in the picture. Both are -1...1 from the middle to the edges.
    /// Corners stay corners, so no black edge shows, and lines away from the middle bow outward, more so along the width.
    public static func bent(x: Double, y: Double, amount: Double) -> (x: Double, y: Double) {
        let scale = (1 + bend * amount * (0.75 * x * x + 0.25 * y * y)) / (1 + bend * amount)
        return (x * scale, y * scale)
    }

    /// How far light spreads where `edgeSoftness` is 1, in pixels of a picture `lensWidth` wide.
    public static let edgeWidth = 4.6

    /// How soft the lens is at a place, 0 in the middle and up to 1.2 in its worst corner. Both are -1...1, `y` downward.
    /// Like a real lens that isn't perfectly centered: the sharpest place lies beside the middle, so one side is softer
    /// than the other and every corner is different. Only the place counts, so nothing moves during a clip.
    public static func edgeSoftness(x: Double, y: Double) -> Double {
        let turn = 2 * Double.pi, across = x - 0.10, down = y + 0.12
        let reach = (across * across + 0.35 * down * down).squareRoot()
        let start = 0.42 + 0.07 * sin(turn * (0.35 * x + 0.60 * y) + 0.9) + 0.04 * sin(turn * (0.90 * x - 0.75 * y) + 2.6)
        let t = max(reach - start, 0) / 0.80
        let uneven = 1 - 0.18 * x * y + 0.16 * sin(turn * (0.45 * x + 0.80 * y) + 4.4)
            + 0.09 * sin(turn * (1.30 * x - 1.10 * y) + 1.7)
        return min(t * t.squareRoot() * uneven, 1.2)
    }

    /// The part of `level` that glows. It starts with no slope, so there is no edge around a highlight.
    public static func excess(_ level: Double, over start: Double) -> Double {
        let over = max(level - start, 0)
        return over * over / (over + 0.5)
    }

    /// The tangent of half the angle that the picture's diagonal covers. A 35 mm frame is 36 x 24 mm.
    public static func cornerTangent(focalLength35: Double) -> Double {
        (18.0 * 18 + 12 * 12).squareRoot() / max(focalLength35, 1)
    }

    /// `radius` is 0 in the middle and 1 in a corner.
    public static func vignette(radius: Double, amount: Double, focalLength35: Double) -> Double {
        let tangent = radius * cornerTangent(focalLength35: focalLength35)
        let cosine2 = 1 / (1 + tangent * tangent)
        return 1 + (cosine2 * cosine2 - 1) * amount
    }

    /// `code` is a finished channel on the screen's own curve, `noise` is -1 to 1.
    public static func grain(code: Double, noise: Double, amount: Double) -> Double {
        min(max(code + noise * grainAmplitude * amount * 4 * code * (1 - code), 0), 1)
    }

    /// Whole pixels that share one noise value, so grain in a 4K copy looks like grain in the preview.
    public static func grainScale(width: Int) -> Int { max(1, Int((Double(width) / designWidth).rounded())) }

    /// Photos blend the noise values that `grainScale` spreads over several pixels, or single ones would show as squares.
    /// That takes contrast away, and this gives it back. Measured on `blueNoise`: 1.8, 1.5 and 1.7 for a scale of 2, 3 and 4.
    public static func photoGrain(scale: Int) -> Double { scale > 1 ? 1.7 : 1 }

    /// The largest of the blurred pictures behind a photo's mist and halation: half the photo, but never more than half
    /// of `designWidth`.
    public static func photoGlowSize(width: Int, height: Int) -> (width: Int, height: Int) {
        let small = max(1, min(width / 2, Int(designWidth) / 2))
        return (small, max(1, height * small / max(width, 1)))
    }

    /// Where the noise tile starts for a frame. The same frame always gets the same grain.
    public static func grainOffset(frameIndex: Int, side: Int) -> (x: Int, y: Int) {
        var random = NoiseGenerator(state: UInt64(bitPattern: Int64(frameIndex)))
        let value = random.next()
        return (Int(value & 0xFFFF_FFFF) % side, Int(value >> 32) % side)
    }

    /// A square of noise without coarse blotches, for tiling: every value from -1 to 1 is equally common, and
    /// neighbors differ more than chance. Takes a moment, so keep the result.
    public static func blueNoise(side: Int) -> [Float] {
        var random = NoiseGenerator(state: 40)
        var values = (0..<side * side).map { _ in Float(Double(random.next() >> 11) / Double(1 << 53)) }
        // Taking away what neighbors have in common bends the distribution, so it is made even again after each round.
        for _ in 0..<3 {
            let coarse = blurred(blurred(values, side: side, step: 1), side: side, step: side)
            values = even(zip(values, coarse).map { $0 - $1 })
        }
        return values
    }

    /// Along rows for `step` 1 and along columns for `step` `side`, wrapping around at the edges.
    private static func blurred(_ values: [Float], side: Int, step: Int) -> [Float] {
        let weights = (-4...4).map { Float(exp(-Double($0 * $0) / (2 * 1.5 * 1.5))) }
        let sum = weights.reduce(0, +)
        var result = [Float](repeating: 0, count: values.count)
        for y in 0..<side {
            for x in 0..<side {
                var total: Float = 0
                for tap in 0..<9 {
                    let place = step == 1 ? y * side + (x + tap - 4 + side) % side : (y + tap - 4 + side) % side * side + x
                    total += values[place] * weights[tap]
                }
                result[y * side + x] = total / sum
            }
        }
        return result
    }

    /// Replaces each value by its rank, from -1 to 1.
    private static func even(_ values: [Float]) -> [Float] {
        let order = values.indices.sorted { (values[$0], $0) < (values[$1], $1) }
        var result = values
        for (rank, index) in order.enumerated() { result[index] = Float(rank) / Float(values.count - 1) * 2 - 1 }
        return result
    }
}

/// SplitMix64: the same numbers on every run.
struct NoiseGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
