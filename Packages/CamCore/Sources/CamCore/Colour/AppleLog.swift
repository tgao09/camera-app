import Foundation

/// Apple Log and Apple Log 2 share this curve. Only their primaries differ.
/// Linear 1.0 is 100% reflectance. Code 0...1 maps to 10-bit luma 64...940.
public enum AppleLog {
    public static let r0 = -0.05641088
    public static let rt = 0.01
    public static let c = 47.28711236
    public static let beta = 0.00964052
    public static let gamma = 0.08550479
    public static let delta = 0.69336945
    public static let pt = c * (rt - r0) * (rt - r0)

    public static func encode(_ linear: Double) -> Double {
        if linear < r0 { return 0 }
        if linear < rt { return c * (linear - r0) * (linear - r0) }
        return gamma * log2(linear + beta) + delta
    }

    public static func decode(_ code: Double) -> Double {
        if code < 0 { return r0 }
        if code < pt { return (code / c).squareRoot() + r0 }
        return exp2((code - delta) / gamma) - beta
    }

    public static func lumaCode10(_ code: Double) -> Int { Int((64 + 876 * code).rounded()) }
    public static func code(fromLuma10 luma: Int) -> Double { Double(luma - 64) / 876 }
}

/// 10-bit video-range YCbCr (BT.2020 matrix) to R'G'B' code values.
public func rgbCode(y: Double, cb: Double, cr: Double) -> (r: Double, g: Double, b: Double) {
    let luma = (y - 64) / 876, u = (cb - 512) / 896, v = (cr - 512) / 896
    return (luma + 1.4746 * v, luma - 0.164553 * u - 0.571353 * v, luma + 1.8814 * u)
}

/// Default view when no look is on: unchanged up to 0.6, then a soft shoulder. Input is linear luma.
public func viewShoulder(_ luma: Double) -> Double {
    guard luma > 0.6 else { return luma }
    let over = luma - 0.6
    return 0.6 + 0.4 * over / (over + 0.4)
}
