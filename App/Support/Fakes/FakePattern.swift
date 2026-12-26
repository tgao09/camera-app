import CamCore
import Foundation

/// The picture that `FakeCamera` sends, as numbers. Tests use the same numbers to know what to expect.
struct FakePattern: Equatable, Sendable {
    static let width = 1920, height = 1080
    static let ramp = PixelRect(x: 0, y: 0, width: 1920, height: 360)
    static let red = PixelRect(x: 100, y: 400, width: 300, height: 300)
    static let clip = PixelRect(x: 500, y: 400, width: 300, height: 300)
    static let nearClip = PixelRect(x: 900, y: 400, width: 300, height: 300)
    static let grey = PixelRect(x: 1300, y: 400, width: 300, height: 300)

    static let counterBits = 24
    /// The frame number in binary, highest bit on the left. White is 1.
    static func counterSquare(_ index: Int) -> PixelRect { PixelRect(x: 120 + index * 70, y: 800, width: 60, height: 60) }

    /// 10-bit video range YCbCr.
    struct Pixel: Equatable, Sendable { var y: UInt16; var cb: UInt16; var cr: UInt16 }

    /// Code value at which the green channel clips.
    var clipCode: Double

    init(iso: Double, calibration: LensCalibration) { clipCode = calibration.green.code(iso: iso) }

    static let background = neutral(AppleLog.encode(0))
    static let greyPixel = neutral(AppleLog.encode(0.18))
    /// Red at the top of the curve and no other light, so red alone is clipped at any ISO.
    static let redPixel = pixel(r: 1, g: AppleLog.encode(0), b: AppleLog.encode(0))
    var clipPixel: Pixel { Self.neutral(clipCode) }
    /// A sixth of a stop under the clip point: inside the amber band, below the red one.
    var nearClipPixel: Pixel { Self.neutral(AppleLog.encode(AppleLog.decode(clipCode) * exp2(-1.0 / 6))) }

    static func counterPixel(_ index: Int, frame: Int) -> Pixel {
        frame >> (counterBits - 1 - index) & 1 == 1 ? neutral(1) : neutral(0)
    }

    static func neutral(_ code: Double) -> Pixel {
        Pixel(y: UInt16(AppleLog.lumaCode10(code)), cb: 512, cr: 512)
    }

    /// The opposite of CamCore's `rgbCode`, BT.2020 matrix.
    static func pixel(r: Double, g: Double, b: Double) -> Pixel {
        let y = 0.2627 * r + 0.6780 * g + 0.0593 * b
        let cb = 512 + 896 * (b - y) / 1.8814, cr = 512 + 896 * (r - y) / 1.4746
        return Pixel(y: UInt16(AppleLog.lumaCode10(y)), cb: UInt16(cb.rounded()), cr: UInt16(cr.rounded()))
    }

    /// Everything except the counter, which changes with every frame.
    func pixel(x: Int, y: Int) -> Pixel {
        func isIn(_ rect: PixelRect) -> Bool {
            x >= rect.x && x < rect.x + rect.width && y >= rect.y && y < rect.y + rect.height
        }
        if isIn(Self.ramp) { return Self.neutral(Double(x) / Double(Self.width - 1)) }
        if isIn(Self.red) { return Self.redPixel }
        if isIn(Self.clip) { return clipPixel }
        if isIn(Self.nearClip) { return nearClipPixel }
        if isIn(Self.grey) { return Self.greyPixel }
        return Self.background
    }

    /// A row of luma, in the way Apple stores 10 bits: in the high bits of 16.
    func lumaRow(_ y: Int) -> [UInt16] { (0..<Self.width).map { pixel(x: $0, y: y).y << 6 } }

    /// A row of Cb and Cr, taking turns, for two rows of the picture. `y` is the upper one.
    func chromaRow(_ y: Int) -> [UInt16] {
        (0..<Self.width / 2).flatMap { x -> [UInt16] in
            let value = pixel(x: x * 2, y: y)
            return [value.cb << 6, value.cr << 6]
        }
    }
}
