import Foundation
import Testing
@testable import CamCore

private func plan(_ mode: VideoMode = FormatChoice.standardMode(.log2), look: Look? = nil, bakes: Bool = true, squeeze: Double? = nil) -> TakePlan {
    TakePlan(mode: mode, stop: .mm24, fileName: "", usesProStorage: false, recordsAudio: false, look: look, bakesLook: bakes, squeeze: squeeze)
}
private func lut(_ effects: LookEffects? = nil) -> Look {
    Look(id: "cube.a", name: "A", kind: .cube(file: "a.cube", input: .appleLog2), effects: effects)
}

@Test func onlyLog2TakesALookIntoTheFile() {
    #expect([VideoMode.Source.log2, .log2OpenGate, .rawOpenGate, .ownLogOpenGate].filter { FormatChoice.standardMode($0).canBakeLook } == [.log2, .log2OpenGate])
}

@Test func aBakedTakeIsStretchedOnceAndForGood() {
    #expect(plan(squeeze: 1.33).fileWidth == 5108 && plan(squeeze: 1.33).playerStretch == 1)
    #expect(plan(bakes: false, squeeze: 1.33).fileWidth == 3840 && plan(bakes: false, squeeze: 1.33).playerStretch == 1.33)
    #expect(plan().fileWidth == 3840 && plan().playerStretch == 1)
}

@Test func heatEndsABakedTakeOnlyWhenTheLookWouldChange() {
    let film = Look(id: "film.a", name: "A", kind: .film(FilmSettings(stockID: "a", printID: nil)))
    #expect(plan(look: film).isTooHot(at: .serious) && !plan(look: film).isTooHot(at: .fair))
    #expect(!plan(look: film, bakes: false).isTooHot(at: .serious))
    #expect(!plan(look: lut()).isTooHot(at: .serious) && plan(look: lut()).isTooHot(at: .critical))
    #expect(plan(look: lut(LookEffects(mist: 0.5))).isTooHot(at: .serious))
    #expect(!plan(look: lut(LookEffects(vignette: 0.5))).isTooHot(at: .serious))
}

@Test func aSlowLookIsNoticedAfterASecond() {
    var pace = LookPace(rate: .fps24)
    for _ in 0..<23 { pace.add(gpuMilliseconds: 40) }
    #expect(!pace.isTooSlow)
    pace.add(gpuMilliseconds: 40)
    #expect(pace.isTooSlow && pace.average == 40)
    for _ in 0..<60 { pace.add(gpuMilliseconds: 20) }
    #expect(!pace.isTooSlow)
    pace.add(gpuMilliseconds: .nan)
    #expect(pace.average == 20)
    #expect(LookPace.limit(.fps24) == 30 && LookPace.limit(FrameRate(frames: 60)) == 12)
}

@Test func theSpaceForABakedTake() {
    let proRes = FormatChoice.standardMode(.log2), hevc = FormatChoice.standardMode(.log2, codec: .hevc10)
    #expect(StorageEstimate.bakedBytesPerSecond(proRes, desqueeze: 1) == StorageEstimate.bytesPerSecond(proRes))
    #expect(StorageEstimate.bakedBytesPerSecond(proRes, desqueeze: 1.33) > 1.32 * StorageEstimate.bytesPerSecond(proRes))
    #expect(StorageEstimate.bakedBytesPerSecond(hevc, desqueeze: 1) == 7_500_000)
}

@Test func aTakeThatWasTooSlowSaysWhatWasTooMuch() {
    func note(_ plan: TakePlan) -> String? {
        TakeResult(plan: plan, startedAt: .init(timeIntervalSince1970: 0), durationSeconds: 1, videoFrames: 24, droppedFrames: 0,
                   failedAppends: 0, bytes: 1, firstFrame: nil, endReason: TakeResult.tooSlow).note
    }
    #expect(note(plan(bakes: false)) == TakeResult.tooSlowNote)
    #expect(note(plan(look: lut())) == plan(look: lut()).tooSlowNote && note(plan(look: lut())) != TakeResult.tooSlowNote)
}
