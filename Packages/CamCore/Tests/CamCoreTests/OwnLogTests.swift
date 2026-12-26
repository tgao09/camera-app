import Foundation
import Testing
@testable import CamCore

private let slow = FrameRate(frames: 24_000, seconds: 1001), pal = FrameRate(frames: 25), fast = FrameRate(frames: 30)

private func mode(_ rate: FrameRate = .fps24, _ codec: VideoCodec = .hevc10) -> VideoMode {
    FormatChoice.standardMode(.ownLogOpenGate, rate: rate, codec: codec)
}

private func checks(live: String = "none", decoded: String? = "none", time: Double = 21, proRes: Bool = true,
                    hevc: Bool = true, speed: BenchCheckResult.Status = .passed,
                    main: BenchCheckResult.Status = .passed) -> [BenchCheckResult] {
    var gate: [String: BenchValue] = ["live.missing": .text(live), "live.packing": .text("mipi")]
    gate["rawDual.decoded.missing"] = decoded.map { .text($0) }
    var values: [String: BenchValue] = ["alone.gpu95thMs": .number(time)]
    if hevc { values["hevc10.frames"] = .number(720) }
    if proRes { values["proRes422HQ.frames"] = .number(720) }
    return [BenchCheckResult(id: 6, name: "", status: main),
            // Another part of check 9 may have failed, which says nothing about these values.
            BenchCheckResult(id: 9, name: "", status: .failed, values: gate),
            BenchCheckResult(id: 12, name: "", status: speed, values: values)]
}

@Test func ownLogStaysHiddenUntilTheBenchHasPassed() {
    #expect(OwnLogOffer([]) == .hidden(.notTested))
    #expect(OwnLogOffer(Array(checks().dropLast())) == .hidden(.notTested))
    #expect(OwnLogOffer(checks(speed: .skipped)) == .hidden(.notTested))
    for status in [BenchCheckResult.Status.failed, .unsure] {
        #expect(OwnLogOffer(checks(speed: status)) == .hidden(.tooSlow))
    }
    #expect(OwnLogOffer(checks(time: 30)) == .hidden(.tooSlow))
    #expect(OwnLogOffer(checks(proRes: false, hevc: false)) == .hidden(.notRecorded))
    #expect(!OwnLogOffer([]).allows(mode(), lens: .wide24))
    #expect(OwnLogOffer([]).allows(FormatChoice.standardMode(.rawOpenGate), lens: .wide24))
}

@Test func ownLogNeedsTheColourValues() {
    // The gains belong to the white balance of the moment, so a file can't stand in for them.
    #expect(OwnLogOffer(checks(live: "red factor, blue factor")) == .hidden(.noColourValues))
    #expect(OwnLogOffer(checks(live: "color matrix", decoded: "color matrix")) == .hidden(.noColourValues))
    #expect(OwnLogOffer(checks(live: "color matrix", decoded: nil)) == .hidden(.noColourValues))
    #expect(OwnLogOffer(checks(live: "black level", decoded: "white level")) == .hidden(.noColourValues))
    let filled = OwnLogOffer(checks(live: "black level, color matrix"))
    #expect(filled.allows(mode(), lens: .wide24))
    #expect(!filled.allows(mode(), lens: .tele100))
}

@Test func ownLogDoesNotNeedARAWRecording() {
    // Without reserved space check 9 can't record RAW, and still sees the frames.
    var results = checks(decoded: nil, proRes: false, main: .skipped)
    results[1].status = .skipped
    #expect(OwnLogOffer(results).allows(mode(), lens: .tele100))
}

@Test func ownLogIsOfferedAsFarAsItWasProven() {
    let all = OwnLogOffer(checks())
    #expect(all == .offered(OwnLogFacts(develop95thMs: 21, codecs: [.hevc10, .proRes422HQ], lenses: Lens.allCases, packing: .mipi)))
    #expect(all.allows(mode(fast, .proRes422HQ), lens: .tele100))
    // 27 ms fit into a frame at 24 and 25 with room to spare, and not at 30.
    let tight = OwnLogOffer(checks(time: 27))
    #expect(tight.allows(mode(), lens: .wide24) && tight.allows(mode(slow), lens: .wide24) && tight.allows(mode(pal), lens: .wide24))
    #expect(!tight.allows(mode(fast), lens: .wide24))
    #expect(!OwnLogOffer(checks(proRes: false)).allows(mode(.fps24, .proRes422HQ), lens: .wide24))
    #expect(!OwnLogOffer(checks(main: .failed)).allows(mode(.fps24, .proRes422HQ), lens: .wide24))
    #expect(OwnLogOffer(checks(main: .failed)).allows(mode(), lens: .wide24))
}

@Test func theOfferSurvivesTheSettingsFile() throws {
    for offer in [OwnLogOffer(checks()), .hidden(.tooSlow)] {
        #expect(try JSONDecoder().decode(OwnLogOffer.self, from: JSONEncoder().encode(offer)) == offer)
    }
}

@Test func aTakeEndsAtOnePercentLost() {
    #expect(!OwnPictureRules.losesTooMuch(0, of: 0, rate: .fps24))
    #expect(!OwnPictureRules.losesTooMuch(4, of: 10, rate: .fps24))     // a hiccup at the start
    #expect(OwnPictureRules.losesTooMuch(5, of: 10, rate: .fps24))
    #expect(!OwnPictureRules.losesTooMuch(14, of: 1440, rate: .fps24))
    #expect(OwnPictureRules.losesTooMuch(15, of: 1440, rate: .fps24))
}

@Test func ownLogStopsEarlierWhenItGetsHot() {
    let log2 = FormatChoice.standardMode(.log2)
    #expect(!mode().isTooHot(at: .fair) && mode().isTooHot(at: .serious) && mode().isTooHot(at: .critical))
    #expect(!log2.isTooHot(at: .serious) && log2.isTooHot(at: .critical) && log2.isTooHot(at: .shutdown))
    #expect(mode().note != nil && log2.note == nil)
}

@Test func ownLogTurnsIntoItsOwnHEVC() {
    let offered = [FormatChoice.standardMode(.log2, codec: .hevc10), mode()]
    #expect(mode(.fps24, .proRes422HQ).hevcInstead(from: offered) == mode())
    #expect(FormatChoice.standardMode(.log2).hevcInstead(from: offered) == offered[0])
}
