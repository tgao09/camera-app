import CamCore
import Foundation
import simd

/// How a shader turns the samples of a frame into light. Same memory as `FrameDecode` in PreviewColour.h.
/// Every matrix is worked out by running CamCore's functions, so the shader can't drift away from them.
struct FrameDecode {
    var toCodes: simd_float3x3
    var toRec2020: simd_float3x3
    var toP3: simd_float3x3
    var toWideGamut: simd_float3x3
    var codeOffset: SIMD3<Float>
    var sampleScale: Float
    var transfer: UInt32
    var isLog2: UInt32
    var padding: UInt32 = 0

    init(_ colour: FrameColour) {
        let origin = colour.nonlinearRGB(y: 0, cb: 0, cr: 0)
        toCodes = Self.matrix { (v: (Double, Double, Double)) in
            let code = colour.nonlinearRGB(y: v.0, cb: v.1, cr: v.2)
            return (code.0 - origin.0, code.1 - origin.1, code.2 - origin.2)
        }
        codeOffset = SIMD3(Float(origin.0), Float(origin.1), Float(origin.2))

        func toAWG(_ linear: (Double, Double, Double)) -> (Double, Double, Double) {
            switch colour.primaries {
            case .appleWideGamut: linear
            case .rec2020: Gamut.rec2020ToAWG(linear)
            case .displayP3: Gamut.p3ToAWG(linear)
            case .rec709: Gamut.rec709ToAWG(linear)
            }
        }
        toWideGamut = Self.matrix(toAWG)
        // Where the frame already has the wanted primaries, the matrix is exactly 1.
        toRec2020 = colour.primaries == .rec2020 ? matrix_identity_float3x3 : Self.matrix { Gamut.awgTo2020(toAWG($0)) }
        toP3 = colour.primaries == .displayP3 ? matrix_identity_float3x3 : Self.matrix { Gamut.awgToP3(toAWG($0)) }

        // Apple keeps 10 bits in the high bits of 16, which `.r16Unorm` reads as 0...1.
        sampleScale = colour.bitDepth == 8 ? 255 : 65535 / 64
        transfer = switch colour.transfer {
        case .appleLog: 0
        case .sRGB: 1
        case .rec709: 2
        case .hlg: 3
        }
        isLog2 = colour.transfer == .appleLog && colour.primaries == .appleWideGamut ? 1 : 0
    }

    /// Changes the light that comes out as linear Rec.2020.
    mutating func apply(_ change: Matrix3) { toRec2020 = Self.matrix { change($0) } * toRec2020 }

    /// The columns of a linear function are its answers for the three unit vectors.
    private static func matrix(_ apply: ((Double, Double, Double)) -> (Double, Double, Double)) -> simd_float3x3 {
        func column(_ v: (Double, Double, Double)) -> SIMD3<Float> {
            let answer = apply(v)
            return SIMD3(Float(answer.0), Float(answer.1), Float(answer.2))
        }
        return simd_float3x3(columns: (column((1, 0, 0)), column((0, 1, 0)), column((0, 0, 1))))
    }
}

/// Colors of the overlays, as Display P3 values with the sRGB curve. The legend of the false colors uses them too.
enum PreviewPalette {
    static let redStripe = SIMD4<Float>(1, 0, 0, 1)
    static let amberStripe = SIMD4<Float>(1, 0.75, 0, 1)

    static let noise = SIMD4<Float>(0.45, 0.10, 0.70, 1)            // purple, below -6 stops
    static let deepShadow = SIMD4<Float>(0.10, 0.30, 0.95, 1)       // blue, -6 to -4
    static let middleGrey = SIMD4<Float>(0.20, 0.75, 0.25, 1)       // green, around 0
    static let lightSkin = SIMD4<Float>(1.00, 0.55, 0.70, 1)        // pink, around +1
    static let nearlyClipped = SIMD4<Float>(1.00, 0.90, 0.10, 1)    // yellow
    static let clipped = SIMD4<Float>(0.95, 0.10, 0.10, 1)          // red
}

/// What the preview shader needs for one frame. Same memory as `PreviewUniforms` in Preview.metal.
struct PreviewUniforms {
    /// Stripes repeat every 16 points and move by 20 points a second.
    static let stripePeriod = 16.0, stripeSpeed = 20.0
    /// No code gets this high, so a limit of this value is never reached.
    private static let never = SIMD3<Float>(repeating: 100)

    var decode: FrameDecode
    var redAt = Self.never
    var amberAt = Self.never
    var redStripe = PreviewPalette.redStripe
    var amberStripe = PreviewPalette.amberStripe
    var noise = PreviewPalette.noise
    var deepShadow = PreviewPalette.deepShadow
    var middleGrey = PreviewPalette.middleGrey
    var lightSkin = PreviewPalette.lightSkin
    var nearlyClipped = PreviewPalette.nearlyClipped
    var clipped = PreviewPalette.clipped
    var stripeOffset: Float = 0
    var pointsPerPixel: Float = 1
    var overlay: UInt32 = 0
    var clipsOnCodes: UInt32 = 0
    var hasLook: UInt32 = 0
    /// Quarter turns, clockwise.
    var turn: UInt32 = 0
    var padding = SIMD2<UInt32>(0, 0)

    /// `clipISO` is the ISO for the clip point, see `RecentISO`.
    init(frame: CameraFrame, settings: PreviewSettings, clipISO: Double, scale: Double, turn: ScreenTurn) {
        self.init(colour: frame.colour, kind: frame.kind, seconds: frame.info.ptsSeconds, settings: settings,
                  clipISO: clipISO, scale: scale, turn: turn)
    }

    init(colour: FrameColour, kind: FrameKind, seconds: Double, settings: PreviewSettings, clipISO: Double,
         scale: Double, turn: ScreenTurn) {
        decode = FrameDecode(colour)
        if kind == .photoPreview {
            // Apple's finished picture has no Log clip point. A channel at 253 of 255 counts as clipped.
            redAt = SIMD3(repeating: 252.5 / 255)      // half a step lower, for the rounding of a Float
            clipsOnCodes = 1
        } else if let calibration = settings.calibration {
            let limits = calibration.thresholds(iso: clipISO)
            redAt = SIMD3(Float(limits.red.red), Float(limits.green.red), Float(limits.blue.red))
            amberAt = SIMD3(Float(limits.red.amber), Float(limits.green.amber), Float(limits.blue.amber))
        }
        if settings.showsFalseColour {
            overlay = 2
        } else if settings.showsZebras, settings.calibration != nil {
            overlay = 1
        }
        // Worked out here in Double, because the clock has too many digits for a Float.
        let moved = (seconds * Self.stripeSpeed).truncatingRemainder(dividingBy: Self.stripePeriod)
        stripeOffset = moved.isFinite ? Float(moved) : 0
        pointsPerPixel = Float(1 / scale)
        self.turn = UInt32(turn.rawValue)
    }
}

/// The ISO for the clip check. While ISO changes, the lower clip point counts, and that belongs to the lower ISO.
struct RecentISO {
    private var lens: Lens?
    private var values: [Double] = []

    mutating func lowest(adding info: FrameInfo) -> Double {
        if lens != info.lens {
            lens = info.lens
            values = []
        }
        values.append(info.iso)
        // A value copied from the device may be a frame or two late.
        let wanted = info.infoIsFromFrame ? 2 : 4
        if values.count > wanted { values.removeFirst(values.count - wanted) }
        return values.min() ?? info.iso
    }
}
