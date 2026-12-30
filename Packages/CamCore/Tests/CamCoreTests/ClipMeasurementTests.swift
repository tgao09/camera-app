import Foundation
import Testing
@testable import CamCore

/// The same numbers in every run.
private struct Noise {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
    /// Roughly a normal distribution with a spread of 1.
    mutating func next() -> Double {
        (0..<12).reduce(-6) { sum, _ in
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return sum + Double(state % 65_536) / 65_536
        }
    }
}

/// A lamp that fills 60% of the picture, in front of a dim ramp. `light` is its brightness at ISO 100, 1/48 s and f/1.48,
/// in stops above middle grey.
private struct Lamp {
    var light = 12.0
    var red = ClipModel(headroomStops: 3.1, kneeISO: 230)
    var green = ClipModel(headroomStops: 3.3, kneeISO: 250)
    var blue = ClipModel(headroomStops: 3.2, kneeISO: 280)
    /// How much earlier the camera clips at 1/24 s.
    var lossAtLongShutter = 0.0

    func histogram(iso: Double, shutter: Double, aperture: Double, seed: UInt64) -> ClipHistogram {
        var noise = Noise(seed)
        var histogram = ClipHistogram()
        let stops = light + log2(iso / 100 * shutter * 48 * pow(1.48 / aperture, 2))
        let loss = shutter > 1 / 30.0 ? lossAtLongShutter : 0
        for index in 0..<4000 {
            func code(_ clip: ClipModel) -> Double {
                let scene = index % 10 < 6 ? stops : stops - 14 + Double(index % 97) / 12
                let limit = AppleLog.decode(clip.code(iso: iso)) * exp2(-loss)
                return AppleLog.encode(min(0.18 * exp2(scene), limit)) + noise.next() * 1.2 / 876
            }
            let (r, g, b) = (code(red), code(green), code(blue))
            let y = 0.2627 * r + 0.6780 * g + 0.0593 * b
            histogram.add(y: (64 + 876 * y).rounded(), cb: (512 + 896 * (b - y) / 1.8814).rounded(),
                          cr: (512 + 896 * (r - y) / 1.4746).rounded())
        }
        return histogram
    }

    func reading(iso: Double, shutter: Double = 1 / 48.0, aperture: Double = 1.48) -> ClipReading {
        let seed = UInt64(iso * 1000 / shutter + aperture * 100)
        return ClipReading(histogram(iso: iso, shutter: shutter, aperture: aperture, seed: seed), iso: iso,
                           shutterSeconds: shutter, aperture: aperture, kelvin: 5600)
    }

    func point(iso: Double, aperture: Double = 1.48) -> ClipPoint {
        ClipPoint(reading(iso: iso, aperture: aperture),
                  confirmedBy: reading(iso: iso, shutter: 1 / 96.0, aperture: aperture))
    }

    func measurement() -> ClipMeasurement {
        var measurement = ClipMeasurement(lens: .wide24)
        measurement.points = ClipMeasurement.isoSteps.map { point(iso: $0) }
        return measurement
    }
}

private func model(_ curve: ClipCurve) throws -> ClipModel {
    struct NoModel: Error {}
    guard case .model(let model, _) = curve else { throw NoModel() }
    return model
}

@Test func aNoisyLampGivesTheClipModelOfEachChannel() throws {
    let lamp = Lamp()
    let calibration = try #require(lamp.measurement().calibration(measuredAt: Date(timeIntervalSince1970: 0)))
    for (curve, truth) in [(calibration.red, lamp.red), (calibration.green, lamp.green), (calibration.blue, lamp.blue)] {
        let found = try model(curve)
        #expect(abs(found.headroomStops - truth.headroomStops) < 0.05)
        #expect(abs(found.kneeISO / truth.kneeISO - 1) < 0.1)
    }
    #expect(calibration.notes.isEmpty)
    #expect(calibration.measuredAt != nil)
}

@Test func aFlatWallIsNoClipPoint() {
    // Bright and even, but nothing clips: the plateau follows the light.
    let wall = Lamp(light: 2.5)
    let full = wall.reading(iso: 100)
    #expect(full.isFlatInAllChannels)
    let point = wall.point(iso: 100)
    #expect(point.red == nil && point.green == nil && point.blue == nil)
}

@Test func aCoveredLensIsNoLamp() {
    // Black is flat and stays where it is with half the light.
    let dark = Lamp(light: -20)
    let histogram = dark.histogram(iso: 100, shutter: 1 / 48.0, aperture: 1.48, seed: 1)
    #expect(histogram.shareAtTop == 0)
    #expect(!dark.reading(iso: 100).isFlatInAllChannels)
    #expect(ClipPoint(dark.reading(iso: 100)).green == nil)
    #expect(dark.measurement().calibration(measuredAt: .now) == nil)
}

@Test func aDimLampLeavesTheLowStepsOut() throws {
    // At ISO 55 and 80 half the light is no longer enough.
    var measurement = Lamp(light: 4.4).measurement()
    let calibration = try #require(measurement.calibration(measuredAt: .now))
    let note = try #require(calibration.notes.first)
    #expect(note.hasPrefix("ISO 55, 80") && calibration.notes.count == 1)
    #expect(abs(try model(calibration.green).headroomStops - 3.3) < 0.05)
    // Three good points are too few for a curve.
    measurement.points = Array(measurement.points.suffix(16).prefix(3))
    #expect(measurement.calibration(measuredAt: .now) == nil)
}

@Test func oneChannelWithoutPointsKeepsTheDefault() throws {
    var measurement = Lamp().measurement()
    for index in measurement.points.indices { measurement.points[index].blue = nil }
    let calibration = try #require(measurement.calibration(measuredAt: .now))
    #expect(calibration.blue == LensCalibration.builtIn(.wide24).blue)
    #expect(calibration.green != LensCalibration.builtIn(.wide24).green)
    #expect(calibration.notes.first == "Blue has too few good points and keeps the default.")
}

@Test func aMovedIrisProvesNothing() {
    let lamp = Lamp()
    let point = ClipPoint(lamp.reading(iso: 400), confirmedBy: lamp.reading(iso: 400, shutter: 1 / 96.0, aperture: 1.6))
    #expect(!point.isComplete)
}

@Test func aWeakLampIsKnownBeforeTheIrisMoves() {
    let shutter = 1 / 96.0 * pow(1.48 / 4, 2)
    for (light, isEnough) in [(12.0, true), (6.5, false)] {
        let lamp = Lamp(light: light)
        #expect(lamp.point(iso: 100).isComplete)
        #expect(lamp.point(iso: 100).stillHolds(in: lamp.reading(iso: 100, shutter: shutter)) == isEnough)
        #expect(lamp.point(iso: 100, aperture: 4).isComplete == isEnough)
    }
}

@Test func otherSettingsThatClipElsewhereAreNoted() throws {
    let lamp = Lamp(lossAtLongShutter: 0.5)
    var measurement = lamp.measurement()
    measurement.variants = [ClipVariant(.iris, lamp.point(iso: 100, aperture: 4)),
                            ClipVariant(.shutter, ClipPoint(lamp.reading(iso: 100, shutter: 1 / 24.0)))]
    var notes = try #require(measurement.calibration(measuredAt: .now)).notes
    #expect(notes.count == 1)
    #expect(notes[0].hasPrefix("1/24 s at ISO 100: clips 3") && notes[0].hasSuffix("codes lower."))

    measurement.variants = [ClipVariant(.iris, Lamp(light: 5).point(iso: 100, aperture: 4))]
    notes = try #require(measurement.calibration(measuredAt: .now)).notes
    #expect(notes == ["f/4 at ISO 100: not enough light to compare."])
}

@Test func thePlateauIsInTheMiddleOfItsPixels() throws {
    var histogram = ClipHistogram()
    #expect(histogram.plateau(.green) == nil && histogram.shareAtTop == 0)
    for _ in 0..<300 { histogram.add(y: 726, cb: 512, cr: 512) }
    for index in 0..<700 { histogram.add(y: Double(100 + index % 500), cb: 512, cr: 512) }
    let plateau = try #require(histogram.plateau(.green))
    #expect(abs(plateau.code - 726) < 0.01 && abs(plateau.share - 0.3) < 0.01)
    #expect(abs(histogram.shareAtTop - 0.3) < 0.01)
    // A few sparkles above don't hide the lamp.
    histogram.add(y: 940, cb: 512, cr: 512)
    #expect(histogram.shareAtTop > 0.29)
}

/// The quick path over the memory of a frame counts exactly what the plain one does, in the central quarter only.
@Test(arguments: [true, false]) func framesAreCountedInTheMiddle(is420: Bool) {
    let width = 64, height = 48, chromaHeight = is420 ? height / 2 : height
    let lumaStride = 160, chromaStride = 144
    var luma = [UInt16](repeating: 0, count: lumaStride / 2 * height)
    var chroma = [UInt16](repeating: 0, count: chromaStride / 2 * chromaHeight)
    func y(_ x: Int, _ row: Int) -> UInt16 { UInt16(200 + (x * 7 + row * 5) % 600) }
    func c(_ x: Int, _ row: Int) -> UInt16 { UInt16(380 + (x * 3 + row * 11) % 260) }
    for row in 0..<height { for x in 0..<width { luma[row * lumaStride / 2 + x] = y(x, row) << 6 } }
    for row in 0..<chromaHeight { for x in 0..<width { chroma[row * chromaStride / 2 + x] = c(x, row) << 6 } }

    var quick = ClipHistogram()
    luma.withUnsafeBytes { luma in
        chroma.withUnsafeBytes { chroma in
            guard let first = luma.baseAddress, let second = chroma.baseAddress else { return }
            quick.add(luma: first, lumaStride: lumaStride, chroma: second, chromaStride: chromaStride,
                      width: width, height: height, chromaHeight: chromaHeight)
        }
    }
    var plain = ClipHistogram()
    for row in stride(from: 12, to: 36, by: 4) {
        for x in stride(from: 16, to: 48, by: 4) {
            let chromaRow = is420 ? row / 2 : row
            plain.add(y: Double(y(x, row)), cb: Double(c(x, chromaRow)), cr: Double(c(x + 1, chromaRow)))
        }
    }
    #expect(quick.pixels == 48 && quick == plain)
}

@Test(arguments: BayerPacking.allCases) func rawWhiteIsFoundInBothOrders(packing: BayerPacking) throws {
    func groups(_ values: [UInt16]) -> [(UInt32, UInt32, UInt32)] {
        stride(from: 0, to: values.count, by: 8).map { at in
            let bytes = stride(from: at, to: at + 8, by: 2).flatMap { packing.bytes(values[$0], values[$0 + 1]) }
            func word(_ first: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(bytes[first + $1]) << UInt32($1 * 8) } }
            return (word(0), word(4), word(8))
        }
    }
    // White at 3900 of 4095, black at 256, all on the 16-bit scale.
    let blown = groups([UInt16](repeating: 3900, count: 80))
    #expect(try #require(BayerPacking.shareAtWhite(blown, black: 256 * 16, white: 3900 * 16)) == 1)
    let grey = groups((0..<80).map { UInt16(1900 + $0 % 7) })
    #expect(try #require(BayerPacking.shareAtWhite(grey, black: 256, white: 3900)) < 0.2)
    #expect(BayerPacking.shareAtWhite(blown, black: 300, white: 300) == nil)
    #expect(BayerPacking.shareAtWhite([], black: 0, white: 4095) == nil)
}

@Test func measuredPointsSurviveTheFile() throws {
    let points = [Lamp().point(iso: 100), Lamp(light: 1).point(iso: 100)]
    let decoded = try JSONDecoder().decode([ClipPoint].self, from: JSONEncoder().encode(points))
    #expect(decoded == points && decoded[1].red == nil)
}
