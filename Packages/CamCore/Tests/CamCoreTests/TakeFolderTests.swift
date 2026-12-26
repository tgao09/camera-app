import Foundation
import Testing
@testable import CamCore

@Test func aFolderIsSortedIntoTakes() {
    let takes = TakeFiles.sorted([
        "A002_1540_24mm.json", "A002_1540_24mm_LOG2 beach.mov", "A002_1540_24mm_LOOK-day250.mov",
        ".A002_1540_24mm_LOOK-day500.mov", "A001_1530_24mm_LOG2.mov", "A001_1530_24mm.json",
        "A010_1600_100mm_LOOK-b.mov", "A010_1600_100mm_LOOK-a.mov", "A010_1600_100mm.json",
        "A011_1601_24mm.json", "holiday.mov", "notes.txt", "P0001_1530_24mm.dng",
    ])
    #expect(takes.map(\.movie) == ["A010_1600_100mm_LOOK-a.mov", "A002_1540_24mm_LOG2 beach.mov",
                                   "A001_1530_24mm_LOG2.mov", "holiday.mov"])
    #expect(takes[0].copies == ["A010_1600_100mm_LOOK-b.mov"] && !takes[0].isCleanTake)
    #expect(takes[1].sidecar == "A002_1540_24mm.json" && takes[1].copies == ["A002_1540_24mm_LOOK-day250.mov"])
    #expect(takes[1].isCleanTake && takes[3].name == nil && takes[3].sidecar == nil)
}

@Test func aFileThatWasCopiedByHandIsATakeOfItsOwn() {
    let takes = TakeFiles.sorted(["A001_1530_24mm_LOG2 2.mov", "A001_1530_24mm_LOG2.mov", "A001_1530_24mm.json"])
    #expect(takes.map(\.movie) == ["A001_1530_24mm_LOG2.mov", "A001_1530_24mm_LOG2 2.mov"])
    #expect(takes.map(\.sidecar) == ["A001_1530_24mm.json", nil])
}

@Test func takesAfterTheRollStayInOrder() {
    #expect(TakeFiles.sorted(["A999_1200_24mm_LOG2.mov", "B001_1201_24mm_LOG2.mov"]).map(\.movie).first
        == "B001_1201_24mm_LOG2.mov")
}

@Test func aNewNameKeepsWhatTheAppNeeds() {
    let movie = "A003_1530_24mm_LOG2.mov"
    #expect(TakeTitle.title(of: movie) == "")
    let named = TakeTitle.renaming(movie, to: " On the beach. ")
    #expect(named == "A003_1530_24mm_LOG2 On the beach.mov")
    #expect(TakeTitle.title(of: named) == "On the beach")
    #expect(TakeName(fileName: named) == TakeName(fileName: movie))
    #expect(TakeTitle.renaming(named, to: "") == movie)
    #expect(TakeTitle.renaming(movie, to: "a/b:c\n?") == "A003_1530_24mm_LOG2 a-b-c--.mov")
    #expect(TakeTitle.renaming("A003_1530_24mm_LOOK-day250.mov", to: "x") == "A003_1530_24mm_LOOK-day250 x.mov")
    #expect(TakeTitle.renaming(movie, to: String(repeating: "👨‍👩‍👧‍👦", count: 80)).utf8.count < 255)
    #expect(TakeTitle.title(of: "holiday.mov") == "holiday")
    #expect(TakeTitle.renaming("holiday.mov", to: "trip") == "trip.mov")
    #expect(TakeTitle.renaming("holiday.mov", to: " . ") == "holiday.mov")
}

@Test func exposuresAreCutToTheTake() {
    func entry(_ time: Double, _ iso: Double) -> ExposureEntry {
        ExposureEntry(ptsSeconds: time, iso: iso, shutterSeconds: 0.02, aperture: 2.8)
    }
    let all = [entry(1, 100), entry(2, 200), entry(5, 400), entry(9, 800)]
    #expect(all.during(start: 3, seconds: 5) == [entry(3, 200), entry(5, 400)])
    #expect(all.during(start: 2, seconds: 1) == [entry(2, 200)])
    #expect([ExposureEntry]().during(start: 0, seconds: 5).isEmpty)
}

@Test func theTimeLeftCountsDownWhileNothingCanBeRead() {
    var clock = TimeLeftClock()
    #expect(clock.secondsLeft(nil, now: 0) == nil)
    #expect(clock.secondsLeft(100, now: 1) == 100)
    #expect(clock.secondsLeft(nil, now: 31) == 70)
    #expect(clock.secondsLeft(nil, now: 500) == 0)
    clock.reset()
    #expect(clock.secondsLeft(nil, now: 501) == nil)
}

@Test func hevcTakesTheNearestMode() {
    let rate25 = FrameRate(frames: 25)
    func mode(_ source: VideoMode.Source, _ rate: FrameRate, _ codec: VideoCodec) -> VideoMode {
        VideoMode(source: source, width: 1, height: 1, rate: rate, codec: codec)
    }
    let offered = [mode(.log2, rate25, .proRes422HQ), mode(.ownLogOpenGate, .fps24, .hevc10),
                   mode(.log2, .fps24, .hevc10), mode(.log2, rate25, .hevc10)]
    #expect(mode(.log2, rate25, .proRes422HQ).hevcInstead(from: offered) == mode(.log2, rate25, .hevc10))
    #expect(mode(.rawOpenGate, .fps24, .proResRAW).hevcInstead(from: offered) == mode(.log2, .fps24, .hevc10))
    #expect(mode(.log2, .fps24, .proRes422HQ).hevcInstead(from: Array(offered.prefix(2))) == nil)
}

@Test func theNoteSaysHowATakeEnded() {
    let mode = VideoMode(source: .log2, width: 3840, height: 2160, rate: .fps24, codec: .proRes422HQ)
    func note(_ reason: String, frames: Int = 24, dropped: Int = 0, bytes: Int64 = 1) -> String? {
        TakeResult(plan: TakePlan(mode: mode, stop: .mm24, fileName: "", usesProStorage: true, recordsAudio: true),
                   startedAt: .distantPast, durationSeconds: 1, videoFrames: frames, droppedFrames: dropped,
                   failedAppends: 0, bytes: bytes, firstFrame: nil, endReason: reason).note
    }
    #expect(note("user") == nil && note("recovered") == nil)
    #expect(note("user", dropped: 2) == "2 frames are missing in this take.")
    #expect(note(TakeResult.tooSlow, dropped: 9) == TakeResult.tooSlowNote)
    #expect(note("storageLow")?.contains("almost full") == true)
    #expect(note("error: writer too slow")?.contains("broke off") == true)
    #expect(note("error: no frames", frames: 0, bytes: 0)?.contains("Nothing") == true)
    #expect(note("error: unreadable", frames: 0)?.contains("in the library") == true)
}

@Test func aZeroWhileTheSpaceIsBusyEndsNoTake() {
    let mode = VideoMode(source: .log2, width: 3840, height: 2160, rate: .fps24, codec: .proRes422HQ)
    #expect(RecordGate.check(mode: mode, usesProStorage: true,
                             storage: ProStorageState(status: .busy, initialBytes: 0, remainingBytes: 0),
                             freeDiskBytes: 0, isRecording: true) == .ready(seconds: nil))
}
