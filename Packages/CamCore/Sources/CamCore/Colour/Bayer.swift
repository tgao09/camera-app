import Foundation

/// 'btp2': eight 12-bit samples in 12 bytes, read as three little-endian 32-bit words.
public func unpackBTP2(_ w0: UInt32, _ w1: UInt32, _ w2: UInt32) -> [UInt16] {
    [w0 & 0xFFF, (w0 >> 12) & 0xFFF, (w0 >> 24) | ((w1 & 0xF) << 8), (w1 >> 4) & 0xFFF,
     (w1 >> 16) & 0xFFF, (w1 >> 28) | ((w2 & 0xFF) << 4), (w2 >> 8) & 0xFFF, w2 >> 20].map { UInt16($0) }
}

/// Raw values match kCVPixelFormat Bayer pattern attachments.
public enum BayerPattern: Int, Codable, Sendable {
    case rggb = 0, grbg = 1, gbrg = 2, bggr = 3
    /// 0 = red, 1 = green, 2 = blue at (x, y).
    public func channel(x: Int, y: Int) -> Int {
        let site = (y & 1) * 2 + (x & 1)
        switch self {
        case .rggb: return [0, 1, 1, 2][site]
        case .grbg: return [1, 0, 2, 1][site]
        case .gbrg: return [1, 2, 0, 1][site]
        case .bggr: return [2, 1, 1, 0][site]
        }
    }
}

/// Malvar-He-Cutler demosaic of one pixel. `s(dx, dy)` returns the neighbour, edges clamped by
/// mirroring so the colour of a site never changes. This is the reference for the Metal kernel.
public func malvar(x: Int, y: Int, pattern: BayerPattern, _ s: (Int, Int) -> Double) -> (r: Double, g: Double, b: Double) {
    let centre = s(0, 0)
    let cross = s(-1, 0) + s(1, 0) + s(0, -1) + s(0, 1)
    let far = s(-2, 0) + s(2, 0) + s(0, -2) + s(0, 2)
    let diagonal = s(-1, -1) + s(1, -1) + s(-1, 1) + s(1, 1)
    let here = pattern.channel(x: x, y: y)
    if here == 1 {
        let alongRow = (5 * centre + 4 * (s(-1, 0) + s(1, 0)) - diagonal - (s(-2, 0) + s(2, 0))
            + 0.5 * (s(0, -2) + s(0, 2))) / 8
        let alongColumn = (5 * centre + 4 * (s(0, -1) + s(0, 1)) - diagonal - (s(0, -2) + s(0, 2))
            + 0.5 * (s(-2, 0) + s(2, 0))) / 8
        let rowIsRed = pattern.channel(x: x + 1, y: y) == 0
        return rowIsRed ? (alongRow, centre, alongColumn) : (alongColumn, centre, alongRow)
    }
    let green = (4 * centre + 2 * cross - far) / 8
    let opposite = (6 * centre + 2 * diagonal - 1.5 * far) / 8
    return here == 0 ? (centre, green, opposite) : (opposite, green, centre)
}
