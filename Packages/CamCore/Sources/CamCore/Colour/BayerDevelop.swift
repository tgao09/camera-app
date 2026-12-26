import Foundation

/// How `btp2` puts eight 12-bit samples into 12 bytes. Apple's header doesn't say, and the sources disagree: a
/// published measurement on an iPhone 17 Pro Max found the MIPI order. So the first frame decides, see `detect`.
public enum BayerPacking: String, Codable, CaseIterable, Sendable {
    /// Samples follow each other from the lowest bit up, as in `unpackBTP2`.
    case littleEndian
    /// Two samples in three bytes: the high eight bits of each, then both low halves.
    case mipi

    /// The two samples in three bytes, given as a little-endian 24-bit number.
    public func pair(_ bytes: UInt32) -> (UInt16, UInt16) {
        switch self {
        case .littleEndian:
            return (UInt16(bytes & 0xFFF), UInt16((bytes >> 12) & 0xFFF))
        case .mipi:
            return (UInt16((bytes & 0xFF) << 4 | (bytes >> 16) & 0xF),
                    UInt16((bytes >> 8 & 0xFF) << 4 | (bytes >> 20) & 0xF))
        }
    }

    /// The inverse of `pair`, for synthetic frames.
    public func bytes(_ first: UInt16, _ second: UInt16) -> [UInt8] {
        switch self {
        case .littleEndian: [UInt8(first & 0xFF), UInt8(first >> 8 | (second & 0xF) << 4), UInt8(second >> 4)]
        case .mipi: [UInt8(first >> 4), UInt8(second >> 4), UInt8((second & 0xF) << 4 | first & 0xF)]
        }
    }

    public func unpack(_ w0: UInt32, _ w1: UInt32, _ w2: UInt32) -> [UInt16] {
        [w0 & 0xFFFFFF, w0 >> 24 | (w1 & 0xFFFF) << 8, w1 >> 16 | (w2 & 0xFF) << 16, w2 >> 8].flatMap { bytes in
            let two = pair(bytes)
            return [two.0, two.1]
        }
    }

    /// Finds the order from the picture itself. Read the wrong way, noise lands in the highest bits, and samples of
    /// the same colour that sit side by side differ wildly. `groups` are words from all over one frame.
    /// Nil when both ways look alike, as in a frame that is black or blown all over. Then ask a later frame.
    public static func detect(_ groups: [(UInt32, UInt32, UInt32)]) -> BayerPacking? {
        func roughness(_ packing: BayerPacking) -> Int {
            groups.reduce(0) { sum, words in
                let s = packing.unpack(words.0, words.1, words.2).map(Int.init)
                return sum + (0..<6).reduce(0) { $0 + abs(s[$1] - s[$1 + 2]) }
            }
        }
        let mipi = roughness(.mipi), little = roughness(.littleEndian)
        guard min(mipi, little) * 5 < max(mipi, little) * 4 else { return nil }
        return mipi < little ? .mipi : .littleEndian
    }
}

/// Everything the develop needs to know about one frame.
public struct BayerParameters: Equatable, Sendable {
    public var pattern: BayerPattern
    public var packing: BayerPacking
    public var black: Double           // on the 12-bit scale of the samples
    public var white: Double
    public var redGain: Double         // the smallest of the three is 1
    public var greenGain: Double
    public var blueGain: Double
    public var cameraToAWG: Matrix3    // scaled so that camera white has a luminance of 1
    public var exposure: Double        // linear value of a sensor-white pixel, 1.0 = 100% reflectance

    /// Takes the values as a pixel buffer carries them. Nil when they can't belong to a real frame.
    public init?(pattern: BayerPattern, packing: BayerPacking, blackLevel: Double, whiteLevel: Double,
                 redFactor: Double, blueFactor: Double, cameraToXYZ: Matrix3, exposure: Double) {
        let numbers = [blackLevel, whiteLevel, redFactor, blueFactor, exposure] + cameraToXYZ.rows
        let whiteLuminance = cameraToXYZ.rows[3...5].reduce(0, +)
        guard numbers.allSatisfy(\.isFinite), blackLevel >= 0, whiteLevel > blackLevel, redFactor > 0, blueFactor > 0,
              exposure > 0, whiteLuminance > 0 else { return nil }
        let scale = whiteLevel > 4095 ? 16.0 : 1          // levels above 12 bits are on a 16-bit scale
        let smallest = min(redFactor, blueFactor, 1)
        self.pattern = pattern
        self.packing = packing
        black = blackLevel / scale
        white = whiteLevel / scale
        redGain = redFactor / smallest
        greenGain = 1 / smallest
        blueGain = blueFactor / smallest
        cameraToAWG = Matrix3(Gamut.xyzToAWG.times(cameraToXYZ).rows.map { $0 / whiteLuminance })
        self.exposure = exposure
    }

    /// Good enough to measure speed when a frame carries no values. The colours mean nothing.
    public static let speedTest = BayerParameters(
        pattern: .rggb, packing: .littleEndian, black: 256, white: 4095, redGain: 2, greenGain: 1, blueGain: 1.6,
        cameraToAWG: Matrix3([1, 0, 0, 0, 1, 0, 0, 0, 1]), exposure: 1.65)

    private init(pattern: BayerPattern, packing: BayerPacking, black: Double, white: Double, redGain: Double,
                 greenGain: Double, blueGain: Double, cameraToAWG: Matrix3, exposure: Double) {
        self.pattern = pattern
        self.packing = packing
        self.black = black
        self.white = white
        self.redGain = redGain
        self.greenGain = greenGain
        self.blueGain = blueGain
        self.cameraToAWG = cameraToAWG
        self.exposure = exposure
    }
}

extension ClipCurve {
    /// The linear value where Apple's Log goes flat at this ISO, 0.18 * 2^h. Unlike `code(iso:)` it doesn't stop at
    /// code 1, so our own Log keeps the right exposure at ISOs where the curve has no room for the brightest pixels.
    public func linearClip(iso: Double) -> Double {
        switch self {
        case .model(let model, _):
            return 0.18 * exp2(model.headroomStops + max(0, log2(iso / model.kneeISO)))
        case .samples(let list):
            guard let last = list.last(where: { $0.code < 0.995 }), iso > last.iso else {
                return AppleLog.decode(code(iso: iso))
            }
            return AppleLog.decode(last.code) * iso / last.iso
        }
    }
}

/// Develops single pixels of a Bayer frame in plain Swift. Bayer.metal must give the same numbers.
public struct BayerReference {
    public let width: Int
    public let height: Int
    public let parameters: BayerParameters
    let raw: (Int, Int) -> UInt16

    public init(width: Int, height: Int, parameters: BayerParameters, raw: @escaping (Int, Int) -> UInt16) {
        self.width = width
        self.height = height
        self.parameters = parameters
        self.raw = raw
    }

    /// Mirrored without repeating the edge, so an even place stays even and keeps its colour.
    static func mirror(_ i: Int, _ count: Int) -> Int { i < 0 ? -i : i >= count ? 2 * count - 2 - i : i }

    /// One sample between black and white, white balanced. The clip keeps blown highlights white instead of pink.
    func site(_ x: Int, _ y: Int) -> Double {
        let x = Self.mirror(x, width), y = Self.mirror(y, height)
        let gain = [parameters.redGain, parameters.greenGain, parameters.blueGain][parameters.pattern.channel(x: x, y: y)]
        return min(1, (Double(raw(x, y)) - parameters.black) / (parameters.white - parameters.black) * gain)
    }

    func logCodes(camera: (r: Double, g: Double, b: Double)) -> (r: Double, g: Double, b: Double) {
        // The demosaic can overshoot next to a bright edge.
        let wide = parameters.cameraToAWG((min(1, camera.r), min(1, camera.g), min(1, camera.b)))
        func encode(_ linear: Double) -> Double { min(1, AppleLog.encode(linear * parameters.exposure)) }
        return (encode(wide.0), encode(wide.1), encode(wide.2))
    }

    /// Log 2 codes of one full-size pixel, 0 to 1.
    public func codes(x: Int, y: Int) -> (r: Double, g: Double, b: Double) {
        logCodes(camera: malvar(x: x, y: y, pattern: parameters.pattern) { site(x + $0, y + $1) })
    }

    /// The same at quarter size, where each 2 x 2 group of sites becomes one pixel.
    public func quarterCodes(x: Int, y: Int) -> (r: Double, g: Double, b: Double) {
        var sums = [0.0, 0.0, 0.0]
        for dy in 0..<2 { for dx in 0..<2 {
            sums[parameters.pattern.channel(x: dx, y: dy)] += site(2 * x + dx, 2 * y + dy)
        } }
        return logCodes(camera: (sums[0], sums[1] / 2, sums[2]))
    }

    /// 10-bit luma.
    public func luma(x: Int, y: Int, quarter: Bool = false) -> Int {
        AppleLog.lumaCode10(Self.weigh(pixel(x, y, quarter)).y)
    }

    /// 10-bit chroma at one place of the chroma plane: 1-2-1 around the even columns, and for 4:2:0 the average of
    /// two rows.
    public func chroma(column: Int, row: Int, halvesRows: Bool, quarter: Bool = false) -> (cb: Int, cr: Int) {
        var cb = 0.0, cr = 0.0
        for y in halvesRows ? [2 * row, 2 * row + 1] : [row] {
            for (dx, weight) in [(-1, 0.25), (0, 0.5), (1, 0.25)] {
                let x = Self.mirror(2 * column + dx, quarter ? width / 2 : width)
                let one = Self.weigh(pixel(x, y, quarter))
                cb += one.cb * weight
                cr += one.cr * weight
            }
        }
        let rows = halvesRows ? 2.0 : 1
        return (Int((512 + 896 * cb / rows).rounded()), Int((512 + 896 * cr / rows).rounded()))
    }

    private func pixel(_ x: Int, _ y: Int, _ quarter: Bool) -> (r: Double, g: Double, b: Double) {
        quarter ? quarterCodes(x: x, y: y) : codes(x: x, y: y)
    }

    /// The BT.2020 matrix, the inverse of `rgbCode`.
    static func weigh(_ p: (r: Double, g: Double, b: Double)) -> (y: Double, cb: Double, cr: Double) {
        let y = 0.2627 * p.r + 0.6780 * p.g + 0.0593 * p.b
        return (y, (p.b - y) / 1.8814, (p.r - y) / 1.4746)
    }
}
