import Foundation

/// A small test card seen through a LUT, so that looks can be told apart before one is used.
/// From left to right skin, dark skin, sky, leaves, red and gray, each from bright at the top to dark at the bottom.
public enum LookSwatch {
    public static let columns = 6
    public static let rows = 16
    /// Linear Rec.709, about as bright as in a well exposed picture.
    private static let colors: [(Double, Double, Double)] = [
        (0.52, 0.30, 0.21), (0.17, 0.085, 0.055), (0.12, 0.20, 0.36), (0.085, 0.13, 0.045), (0.36, 0.035, 0.03), (0.18, 0.18, 0.18),
    ]
    /// Stops above and below that.
    private static let brightest = 2.0, darkest = -3.0

    /// Red, green, blue and 255 for each field, row by row from the top. Display P3 with the sRGB curve.
    public static func pixels(_ cube: CubeFile, input: CubeInput, strength: Double = 1) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(rows * columns * 4)
        for row in 0..<rows {
            let light = pow(2, brightest + (darkest - brightest) * Double(row) / Double(rows - 1))
            for color in colors {
                let scene = Gamut.awgTo2020(Gamut.rec709ToAWG((color.0 * light, color.1 * light, color.2 * light)))
                let seen = CubeLook.apply(cube, input: input, strength: strength, rec2020: scene)
                bytes += [byte(seen.0), byte(seen.1), byte(seen.2), 255]
            }
        }
        return bytes
    }

    private static func byte(_ linear: Double) -> UInt8 {
        let value = min(max(linear, 0), 1)
        return UInt8(((value <= 0.0031308 ? 12.92 * value : 1.055 * pow(value, 1 / 2.4) - 0.055) * 255).rounded())
    }
}
