import Foundation
import Testing
@testable import CamCore

private let log2 = FormatChoice.standardMode(.log2)

private func makeTake(mode: VideoMode = log2, seconds: Double = 20, layout: String = "singleStream",
                      change: (inout TakeResult, inout TakeReadBack) -> Void = { _, _ in }) -> BenchTake {
    let plan = TakePlan(mode: mode, stop: .mm24, fileName: "a.mov", usesProStorage: true, recordsAudio: true)
    let frames = Int(seconds * mode.rate.value)
    var result = TakeResult(plan: plan, startedAt: .now, durationSeconds: seconds, videoFrames: frames, droppedFrames: 0,
                            failedAppends: 0, bytes: 1, firstFrame: nil, endReason: "user")
    let times = (0..<frames).map { Double($0) / mode.rate.value }
    var file = TakeReadBack(codec: BenchRules.codecs(for: mode.codec)[0], width: mode.width, height: mode.height,
                            frames: frames, gaps: FrameGaps(times: times, rate: mode.rate), logTransfer: "AppleLog2",
                            transfer: nil, matrix: "ITU_R_2020", primaries: nil, audio: "lpcm 48000 24",
                            bytesPerSecond: 88e6, metadata: ["mdta/make"])
    change(&result, &file)
    var take = BenchTake(check: 6, layout: layout, wantedSeconds: seconds, result: result, readBack: file,
                         stopToClosedSeconds: 1)
    take.problems = BenchRules.problems(of: take)
    return take
}

@Test func aGoodTakePasses() {
    #expect(makeTake().problems == [])
    #expect(makeTake(mode: FormatChoice.standardMode(.rawOpenGate)) { $1.logTransfer = nil }.problems == [])
    #expect(makeTake { result, _ in result.droppedFrames = 1 }.problems == [])
}

@Test func eachFlawIsNamed() {
    #expect(makeTake { result, _ in result.droppedFrames = 2 }.problems == ["2 frames are missing."])
    #expect(makeTake { result, _ in result.failedAppends = 1 }.problems.count == 1)
    #expect(makeTake { _, file in file.frames = 470 }.problems.count == 1)
    #expect(makeTake { _, file in file.width = 1920 }.problems.count == 1)
    #expect(makeTake { _, file in file.codec = "hvc1" }.problems.count == 1)
    #expect(makeTake { _, file in file.gapWorstErrorMs = 1.2 }.problems.count == 1)
    #expect(makeTake { _, file in file.logTransfer = nil }.problems == ["The color tags are none and ITU_R_2020."])
    #expect(makeTake { result, _ in result.endReason = "thermal" }.problems.count == 1)
    #expect(makeTake { result, file in (result.videoFrames, file.frames) = (100, 100) }.problems.count == 1)
    #expect(makeTake(mode: FormatChoice.standardMode(.rawOpenGate)) { $1.metadata = [] }.problems.count == 1)
    var late = makeTake()
    late.stopToClosedSeconds = 11
    #expect(BenchRules.problems(of: late).count == 1)
    late.stopToClosedSeconds = nil
    late.readBack = nil
    late.readBackError = "gone"
    #expect(BenchRules.problems(of: late) == ["The file couldn't be read back: gone."])
}

@Test func gapsIgnoreOrderAndMissingFrames() {
    let frame = 1.0 / 24
    let gaps = FrameGaps(times: [0, 2, 1, 4].map { $0 * frame }, rate: .fps24)
    #expect(abs(gaps.shortest - 1000 * frame) < 1e-6)
    #expect(abs(gaps.longest - 2000 * frame) < 1e-6)
    #expect(gaps.worstError < 1e-6)
    #expect(gaps.missingAt.count == 1 && abs(gaps.missingAt[0] - 2 * frame) < 1e-6)
    let late = FrameGaps(times: [0, frame + 0.003, 2 * frame], rate: .fps24)
    #expect(abs(late.worstError - 3) < 1e-6)
    #expect(FrameGaps(times: [1], rate: .fps24).longest == 0)
}

@Test func takesSayWhatTheyProveAboutTheLayout() {
    let unrelated = ["error: writer too slow"]
    func outcome(_ take: BenchTake) -> LayoutTrial.Outcome? { LayoutTrial(take, unrelated: unrelated)?.outcome }
    #expect(outcome(makeTake()) == .works)
    #expect(outcome(makeTake { result, _ in result.droppedFrames = 3 }) == .flawed)
    #expect(outcome(makeTake { result, _ in result.droppedFrames = 20 }) == .broken)
    #expect(outcome(makeTake { result, _ in result.endReason = "error: no frames" }) == .broken)
    #expect(outcome(makeTake { result, _ in result.endReason = unrelated[0] }) == nil)
    #expect(outcome(makeTake { result, _ in result.endReason = "thermal" }) == nil)
}

@Test func aLayoutIsOnlySwitchedOffWhenAnotherOneWorks() {
    func trial(_ check: Int, _ layout: String, _ outcome: LayoutTrial.Outcome) -> LayoutTrial {
        LayoutTrial(check: check, mode: log2, layout: layout, outcome: outcome)
    }
    #expect(LayoutVerdict.list([trial(6, "singleStream", .broken)]) == [])
    #expect(LayoutVerdict.list([trial(6, "singleStream", .broken), trial(7, "movieFile", .works)])
            == [LayoutVerdict(mode: log2, layout: "singleStream", works: false),
                LayoutVerdict(mode: log2, layout: "movieFile", works: true)])
    // It failed to start once, and recorded well later.
    #expect(LayoutVerdict.list([trial(3, "singleStream", .broken), trial(6, "singleStream", .works)])
            == [LayoutVerdict(mode: log2, layout: "singleStream", works: true)])
    #expect(LayoutVerdict.list([trial(6, "singleStream", .flawed), trial(7, "movieFile", .works)]).map(\.layout)
            == ["movieFile"])
}

@Test func resultsRoundTripWithNumbersAndTexts() throws {
    let result = BenchCheckResult(id: 6, name: "ProRes Log 2", status: .passed, seconds: 31.2,
                                  values: ["gpuMs": BenchValue(6), "kind": .text("a"), "odd": BenchValue(.infinity)])
    let data = try JSONEncoder().encode(result)
    let again = try JSONDecoder().decode(BenchCheckResult.self, from: data)
    #expect(again == result)
    #expect(again.values["odd"] == .text("inf"))
    #expect(!String(decoding: data, as: UTF8.self).contains("answer"))
}
