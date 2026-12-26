import Foundation

extension FrameColour {
    /// The reference for every shader that reads camera frames. `y`, `cb` and `cr` are whole code values at
    /// `bitDepth`. The result is linear Rec.2020, where 1.0 is 100% reflectance or display white.
    public func linearRec2020(y: Double, cb: Double, cr: Double) -> (Double, Double, Double) {
        let code = nonlinearRGB(y: y, cb: cb, cr: cr)
        let linear = (decode(code.0), decode(code.1), decode(code.2))
        return switch primaries {
        case .rec2020: linear
        case .appleWideGamut: Gamut.awgTo2020(linear)
        case .displayP3: Gamut.awgTo2020(Gamut.p3ToAWG(linear))
        case .rec709: Gamut.awgTo2020(Gamut.rec709ToAWG(linear))
        }
    }

    public func nonlinearRGB(y: Double, cb: Double, cr: Double) -> (Double, Double, Double) {
        let unit = Double(1 << (bitDepth - 8))
        let luma = isFullRange ? y / (256 * unit - 1) : (y - 16 * unit) / (219 * unit)
        let chromaRange = isFullRange ? 256 * unit - 1 : 224 * unit
        let u = (cb - 128 * unit) / chromaRange, v = (cr - 128 * unit) / chromaRange
        let k = matrix.weights
        let red = luma + 2 * (1 - k.red) * v
        let blue = luma + 2 * (1 - k.blue) * u
        return (red, (luma - k.red * red - k.blue * blue) / (1 - k.red - k.blue), blue)
    }

    func decode(_ code: Double) -> Double {
        switch transfer {
        case .appleLog: return AppleLog.decode(code)
        case .sRGB:
            let c = max(code, 0)
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        case .rec709:
            let c = max(code, 0)
            return c < 0.081 ? c / 4.5 : pow((c + 0.099) / 1.099, 1 / 0.45)
        case .hlg:
            // Scaled so the 75% signal, HLG's reference white, becomes 1.0.
            let a = 0.17883277, b = 0.28466892, c = 0.55991073
            let scene = { (e: Double) in e <= 0.5 ? e * e / 3 : (exp((e - c) / a) + b) / 12 }
            return scene(max(code, 0)) / scene(0.75)
        }
    }
}
