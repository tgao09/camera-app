import Foundation

/// The normal view without the last clamp: linear Display P3 in and out, everything above 0.6 rolled off softly.
/// All channels are scaled alike, so the hue stays.
public func normalViewUnclamped(p3: (Double, Double, Double)) -> (Double, Double, Double) {
    let luma = 0.2290 * p3.0 + 0.6917 * p3.1 + 0.0793 * p3.2
    let scale = luma > 0.6 ? viewShoulder(luma) / luma : 1
    return (p3.0 * scale, p3.1 * scale, p3.2 * scale)
}

/// What a LUT does to a pixel, as the reference for Cube.metal.
public enum CubeLook {
    /// The LUT's output is read as Rec.709 with this gamma, and a Rec.709 LUT gets its input that way too.
    public static let gamma = 2.4

    public static func p3To709(_ v: (Double, Double, Double)) -> (Double, Double, Double) {
        Gamut.awgTo709(Gamut.p3ToAWG(v))
    }
    public static func rec709ToP3(_ v: (Double, Double, Double)) -> (Double, Double, Double) {
        Gamut.awgToP3(Gamut.rec709ToAWG(v))
    }

    /// Linear Rec.2020 to the numbers this kind of LUT expects.
    public static func input(_ rec2020: (Double, Double, Double), for input: CubeInput) -> (Double, Double, Double) {
        switch input {
        case .appleLog2: return each(Gamut.rec2020ToAWG(rec2020), AppleLog.encode)
        case .appleLog: return each(rec2020, AppleLog.encode)
        case .rec709:
            let view = normalViewUnclamped(p3: Gamut.rec2020ToP3(rec2020))
            return each(p3To709(view)) { pow(clamped($0), 1 / gamma) }
        }
    }

    /// The finished pixel, linear Display P3. `strength` mixes the LUT with the normal view in linear light.
    /// `log2Code` is for frames that already are Apple Log 2: such a LUT gets the codes exactly as they came.
    public static func apply(_ cube: CubeFile, input: CubeInput, strength: Double, rec2020: (Double, Double, Double),
                             log2Code: (Double, Double, Double)? = nil) -> (Double, Double, Double) {
        var place = self.input(rec2020, for: input)
        if input == .appleLog2, let log2Code { place = log2Code }
        let out = each(cube.sample(place.0, place.1, place.2)) { pow(clamped($0), gamma) }
        let look = rec709ToP3(out)
        let normal = each(normalViewUnclamped(p3: Gamut.rec2020ToP3(rec2020)), clamped)
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * strength }
        return (mix(normal.0, look.0), mix(normal.1, look.1), mix(normal.2, look.2))
    }

    /// The LUT that ships with the app: the normal view, for Apple Log 2.
    /// `scripts/make-neutral-lut.sh` writes it to App/Resources/LUTs/neutral709.cube.
    public static func neutral709() throws -> CubeFile {
        try CubeFile(title: "Neutral 709", size: 33) { r, g, b in
            let linear = Gamut.awgTo2020((AppleLog.decode(r), AppleLog.decode(g), AppleLog.decode(b)))
            // Six digits are far finer than the shader's texture and keep the file small.
            return each(input(linear, for: .rec709)) { ($0 * 1e6).rounded() / 1e6 }
        }
    }

    private static func clamped(_ value: Double) -> Double { min(max(value, 0), 1) }
    private static func each(_ v: (Double, Double, Double), _ f: (Double) -> Double) -> (Double, Double, Double) {
        (f(v.0), f(v.1), f(v.2))
    }
}

extension CubeInput {
    /// What a LUT probably expects, from its title and its file name. Apple Log 2 unless they say something else.
    public static func guess(from texts: String?...) -> CubeInput {
        let text = texts.compactMap { $0 }.joined(separator: " | ").lowercased()
        // The 2 of "Log 2383" belongs to a film stock, and S-Log2 is another maker's curve.
        if text.contains(/(?:^|[^a-z]|apple[ _.\-]*)log[ _.\-]*2(?![0-9])/), !text.contains(/s[ _.\-]?log/) {
            return .appleLog2
        }
        if text.contains(/apple[ _.\-]*log|(?:^|[^a-z])alog/) { return .appleLog }
        if text.contains(/709/), !text.contains("log") { return .rec709 }
        return .appleLog2
    }

    /// For the screen.
    public var title: String {
        switch self {
        case .appleLog2: "Apple Log 2"
        case .appleLog: "Apple Log"
        case .rec709: "Rec.709"
        }
    }
}
