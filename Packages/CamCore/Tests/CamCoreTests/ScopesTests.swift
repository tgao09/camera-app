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

/// Gravity while the phone is turned clockwise by this much from how `turn` wants it.
private func gravity(_ turn: ScreenTurn, clockwise degrees: Double = 0) -> (x: Double, y: Double) {
    let angle = degrees * .pi / 180
    return switch turn {
    // Home side right: the phone's right edge is up, so gravity points to -x. Turned clockwise, its top rises.
    case .homeRight: (-cos(angle), -sin(angle))
    case .upright: (sin(angle), -cos(angle))
    case .homeLeft: (cos(angle), sin(angle))
    }
}

@Test func theHorizonFollowsGravity() throws {
    for turn in ScreenTurn.allCases {
        func level(clockwise degrees: Double) throws -> HorizonLevel {
            let pull = gravity(turn, clockwise: degrees)
            return try #require(HorizonLevel(gravityX: pull.x, y: pull.y, z: 0, turn: turn))
        }
        #expect(try level(clockwise: 0).isLevel)
        #expect(abs(try level(clockwise: 5).degrees + 5) < 1e-9)
        #expect(abs(try level(clockwise: -30).degrees - 30) < 1e-9)
        #expect(try level(clockwise: 0.49).isLevel)
        #expect(try !level(clockwise: 0.51).isLevel)
    }
    #expect(HorizonLevel(gravityX: 0, y: 0, z: -1, turn: .homeRight) == nil)
    #expect(HorizonLevel(gravityX: 0, y: 0, z: 0, turn: .homeRight) == nil)
    #expect(HorizonLevel(gravityX: -0.7, y: 0, z: -0.7, turn: .homeRight)?.isLevel == true)
}

@Test func theScreenTurnsOnlyWhenThePhoneClearlyDoes() {
    for old in ScreenTurn.allCases {
        for new in ScreenTurn.allCases {
            let pull = gravity(new)
            #expect(old.following(gravityX: pull.x, y: pull.y, z: 0) == new)
        }
        // Flat on a table, upside down, and no reading at all.
        #expect(old.following(gravityX: 0.1, y: -0.1, z: -0.99) == old)
        #expect(old.following(gravityX: 0, y: 1, z: 0) == old)
        #expect(old.following(gravityX: .nan, y: 0, z: 0) == old)
    }
    // From upright towards home side right, which is counterclockwise.
    let halfway = gravity(.upright, clockwise: -50), further = gravity(.upright, clockwise: -58)
    #expect(ScreenTurn.upright.following(gravityX: halfway.x, y: halfway.y, z: 0) == .upright)
    #expect(ScreenTurn.upright.following(gravityX: further.x, y: further.y, z: 0) == .homeRight)
}

@Test func filesTurnAsTheScreenDid() {
    #expect(ScreenTurn.upright.fileDegrees(level: nil) == 90)
    #expect(ScreenTurn.upright.fileDegrees(level: 0) == 90)       // the phone was just being turned
    #expect(ScreenTurn.upright.fileDegrees(level: 270) == 270)    // upside down
    #expect(ScreenTurn.homeRight.fileDegrees(level: 180) == 180)
    #expect(ScreenTurn.homeLeft.fileDegrees(level: 180) == 180)
    #expect(ScreenTurn.homeLeft.fileDegrees(level: 0) == 0)
}
