import CamCore
import Foundation
import Testing

private func bins(_ filled: [Int: UInt32]) -> [UInt32] {
    (0..<CodeHistogram.binCount).map { filled[$0] ?? 0 }
}

@Test func binsFollowTheCodes() {
    #expect(CodeHistogram.bin(ofCode: -0.1) == 0)
    #expect(CodeHistogram.bin(ofCode: 0) == 0)
    #expect(CodeHistogram.bin(ofCode: 0.5) == 128)
    #expect(CodeHistogram.bin(ofCode: 1) == 255)
    #expect(CodeHistogram.bin(ofCode: 1.09) == 255)
    // Every 10-bit code lands in the same bin with a Float as with a Double.
    for luma in 0...1023 {
        let code = AppleLog.code(fromLuma10: luma)
        let float = Float(luma) / 876 - 64.0 / 876
        #expect(CodeHistogram.bin(ofCode: code) == CodeHistogram.bin(ofCode: Double(float)), "luma \(luma)")
    }
    #expect(CodeHistogram(counts: [1, 2, 3]) == nil)
    var counts = [UInt32](repeating: 0, count: 768)
    (counts[0], counts[256], counts[767]) = (1, 2, 3)
    let histogram = CodeHistogram(counts: counts)
    #expect(histogram?.red[0] == 1 && histogram?.green[0] == 2 && histogram?.blue[255] == 3)
}

@Test func theAxisIsInStops() {
    #expect(StopAxis.position(ofStops: -8) == 0)
    #expect(StopAxis.position(ofStops: 7) == 1)
    #expect(abs(StopAxis.position(ofStops: 0) - 8.0 / 15) < 1e-12)
    #expect(StopAxis.position(ofStops: -.infinity) == 0)
    #expect(StopAxis.position(ofStops: 9) == 1)
    #expect(abs(StopAxis.stops(ofCode: AppleLog.encode(0.18))) < 1e-9)
    #expect(abs(StopAxis.stops(ofCode: AppleLog.encode(0.72)) - 2) < 1e-9)
    #expect(StopAxis.stops(ofCode: 0.1) == -.infinity)
    // The built-in clip point is 3.2 stops above middle grey.
    let clip = StopAxis.stops(ofCode: LensCalibration.builtIn(.wide24).green.code(iso: 100))
    #expect(abs(clip - 3.2) < 1e-9)
}

@Test func lightLandsAtItsStop() throws {
    for stops in [-3.0, -1, 0, 1, 3.2, 5, 6] {
        let bin = CodeHistogram.bin(ofCode: AppleLog.encode(0.18 * exp2(stops)))
        let columns = StopAxis.columns(bins([bin: 1000]))
        #expect(abs(columns.reduce(0, +) - 1000) < 1e-6)
        let peak = try #require(columns.indices.max { columns[$0] < columns[$1] })
        let middle = -8 + (Double(peak) + 0.5) / 8
        #expect(abs(middle - stops) < 0.15, "\(stops) stops came out at \(middle)")
    }
}

@Test func nothingIsLostAtTheEnds() {
    let black = StopAxis.columns(bins([0: 500, 20: 500]))
    #expect(abs(black[0] - 1000) < 1e-6)
    // Codes end at +6.1 stops, so the brightest bin is on the axis.
    let white = StopAxis.columns(bins([255: 1000]))
    #expect(abs(white.reduce(0, +) - 1000) < 1e-6)
    #expect(white[..<110].allSatisfy { $0 == 0 })
}

/// The same number of pixels per stop must draw a flat line, or the axis would bend the picture. Uses 10-bit codes.
@Test func evenLightDrawsAnEvenLine() {
    var counts = bins([:])
    for step in 0..<90_000 {
        let stops = -3 + 9 * Double(step) / 90_000
        let luma = AppleLog.lumaCode10(AppleLog.encode(0.18 * exp2(stops)))
        counts[CodeHistogram.bin(ofCode: AppleLog.code(fromLuma10: luma))] += 1
    }
    let columns = StopAxis.columns(counts)
    for column in 42..<110 { #expect(abs(columns[column] - 1250) < 1250 * 0.2, "column \(column): \(columns[column])") }
}

@Test func aFlatAreaDoesNotHideTheRest() {
    var channel = [Double](repeating: 10, count: StopAxis.columnCount)
    #expect(StopAxis.fullHeight([channel]) == 10)
    channel[0] = 5000           // black border: collected at the end, and allowed to run over the top
    channel[60] = 5000
    #expect(StopAxis.fullHeight([channel]) < 1000)
    #expect(StopAxis.fullHeight([[], []]) == 1)
}

@Test(arguments: [24.0, 24_000.0 / 1001, 25, 30, 60, 120]) func thePacerKeepsTwelveASecond(rate: Double) {
    var pacer = FramePacer(perSecond: 12)
    let start = 81_234.567
    let taken = (0..<Int(rate * 10)).count { pacer.takes(start + Double($0) / rate) }
    #expect((117...123).contains(taken), "\(taken) of 10 seconds at \(rate)")
}

@Test func thePacerSurvivesClocks() {
    var pacer = FramePacer(perSecond: 12)
    // 3: the clock started again. 50: after a pause.
    let taken = [100, 100.02, .nan, 3, 3.04, 50, 50.04].map { pacer.takes($0) }
    #expect(taken == [true, false, false, true, false, true, false])
}

@Test func theHorizonFollowsGravity() throws {
    func turned(clockwise degrees: Double, homeSideLeft: Bool) throws -> HorizonLevel {
        // Home side right: the phone's right edge is up, so gravity points to -x. Turned clockwise, its top rises.
        let angle = degrees * .pi / 180, side = homeSideLeft ? -1.0 : 1.0
        return try #require(HorizonLevel(gravityX: -cos(angle) * side, y: -sin(angle) * side, z: 0, homeSideLeft: homeSideLeft))
    }
    for homeSideLeft in [false, true] {
        #expect(try turned(clockwise: 0, homeSideLeft: homeSideLeft).isLevel)
        #expect(abs(try turned(clockwise: 5, homeSideLeft: homeSideLeft).degrees + 5) < 1e-9)
        #expect(abs(try turned(clockwise: -30, homeSideLeft: homeSideLeft).degrees - 30) < 1e-9)
        #expect(try turned(clockwise: 0.49, homeSideLeft: homeSideLeft).isLevel)
        #expect(try !turned(clockwise: 0.51, homeSideLeft: homeSideLeft).isLevel)
    }
    #expect(HorizonLevel(gravityX: 0, y: 0, z: -1, homeSideLeft: false) == nil)
    #expect(HorizonLevel(gravityX: 0, y: 0, z: 0, homeSideLeft: false) == nil)
    #expect(HorizonLevel(gravityX: -0.7, y: 0, z: -0.7, homeSideLeft: false)?.isLevel == true)
}
