import Foundation
import Testing
@testable import CamCore

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
    return calendar
}()
private let halfPastThree = Date(timeIntervalSince1970: 1_798_299_000)     // 26 Dec 2026, 15:30 UTC
private let proRes4K = VideoMode(source: .log2, width: 3840, height: 2160, rate: .fps24, codec: .proRes422HQ)

private func nextVideo(after names: [String]) -> String {
    TakeName.next(.video, in: names, at: halfPastThree, stop: .mm24, calendar: utc).stem
}

// MARK: Names

@Test func namesFollowTheSpec() {
    let first = TakeName.next(.video, in: [], at: halfPastThree, stop: .mm24, calendar: utc)
    #expect(first.take(.log2) == "A001_1530_24mm_LOG2.mov")
    #expect(first.sidecar == "A001_1530_24mm.json")
    #expect(first.finished(lookID: "film.day250.print83", existing: []) == "A001_1530_24mm_LOOK-day250-print83.mov")
    #expect(first.finished(lookID: "cube.0123456789ab", existing: []) == "A001_1530_24mm_LOOK-0123456789ab.mov")
    #expect(first.finished(lookID: "film.my look/2", existing: []) == "A001_1530_24mm_LOOK-my-look-2.mov")
    let photo = TakeName.next(.photo, in: ["A007_1200_24mm_LOG2.mov"], at: halfPastThree, stop: .mm24, calendar: utc)
    #expect(photo.photo(.proRAW48) == "P0001_1530_24mm.dng" && photo.photo(.bayer12) == "P0001_1530_24mm.dng")
    #expect(photo.photo(.heif48) == "P0001_1530_24mm.heic")
    #expect(photo.finished(lookID: "film.portrait400.print83", existing: []) == "P0001_1530_24mm_LOOK-portrait400-print83.heic")
    #expect(photo.finished(lookID: "normal", existing: [], ending: ".jpg") == "P0001_1530_24mm_LOOK-normal.jpg")
    let early = TakeName(series: .video, number: 2, hour: 7, minute: 5, stop: .mm200)
    #expect(early.take(.raw) == "A002_0705_200mm_RAW.mov")
}

@Test func finishedCopiesNeverShareAName() {
    let name = TakeName(series: .video, number: 1, hour: 15, minute: 30, stop: .mm24)
    var folder: [String] = []
    for id in ["film.a.b", "film.a-b", "film.a.b"] { folder.append(name.finished(lookID: id, existing: folder)) }
    #expect(folder == ["A001_1530_24mm_LOOK-a-b.mov", "A001_1530_24mm_LOOK-a-b-2.mov", "A001_1530_24mm_LOOK-a-b-3.mov"])
}

@Test func namesUseLocalTime() {
    var newYork = utc
    newYork.timeZone = TimeZone(secondsFromGMT: -5 * 3600) ?? .current
    #expect(TakeName.next(.video, in: [], at: halfPastThree, stop: .mm13, calendar: newYork).stem == "A001_1030_13mm")
}

@Test func namesCountOnFromTheHighest() {
    #expect(nextVideo(after: ["A002_1200_24mm_LOG2.mov", "A010_1201_13mm.json", "A004_1202_24mm_OG.mov"]) == "A011_1530_24mm")
    // Only a finished copy is left, tony added a word, and other files don't matter.
    #expect(nextVideo(after: ["A005_1200_24mm_LOOK-day250-print83.mov"]) == "A006_1530_24mm")
    #expect(nextVideo(after: ["A005_1200_24mm beach.mov"]) == "A006_1530_24mm")
    #expect(nextVideo(after: ["C300 test.mov", "P0044_1200_24mm.dng", ".DS_Store", "", "A000_1200_24mm.mov"]) == "A001_1530_24mm")
}

@Test func namesRollOver() {
    #expect(nextVideo(after: ["A999_1200_24mm_LOG2.mov"]) == "B001_1530_24mm")
    #expect(nextVideo(after: ["A999_1200_24mm_LOG2.mov", "B001_1201_24mm_LOG2.mov"]) == "B002_1530_24mm")
    // The end of the alphabet still gives a new name each time.
    #expect(nextVideo(after: ["Z999_1200_24mm_LOG2.mov"]) == "Z1000_1530_24mm")
    #expect(nextVideo(after: ["Z1000_1200_24mm_LOG2.mov"]) == "Z1001_1530_24mm")
    let photos = TakeName.next(.photo, in: ["P9999_1200_24mm.dng"], at: halfPastThree, stop: .mm24, calendar: utc)
    #expect(photos.stem == "P10000_1530_24mm")
}

@Test func namesReadBack() {
    // Roll P of video has three digits, photos have four.
    for number in [1, 998, 999, 1000, 15 * 999 + 1, 16 * 999, 26 * 999, 26 * 999 + 1] {
        let name = TakeName(series: .video, number: number, hour: 23, minute: 59, stop: .mm48)
        #expect(TakeName(fileName: name.take(.baked)) == name)
    }
    for number in [1, 999, 1000, 10000] {
        let name = TakeName(series: .photo, number: number, hour: 0, minute: 0, stop: .mm100)
        #expect(TakeName(fileName: name.photo(.proRAW48)) == name)
    }
    for bad in ["A001_2530_24mm.mov", "A001_1560_24mm.mov", "A001_1530_35mm.mov", "A001_1530_24mmx.mov",
                "a001_1530_24mm.mov", "B1000_1530_24mm.mov", "A01_1530_24mm.mov"] {
        #expect(TakeName(fileName: bad) == nil, "\(bad)")
    }
}

@Test func kindsFollowTheMode() {
    #expect(TakeKind(.log2) == .log2 && TakeKind(.log2OpenGate) == .openGate)
    #expect(TakeKind(.rawOpenGate) == .raw && TakeKind(.ownLogOpenGate) == .ownLog)
    #expect(TakeKind(.ownLogOpenGate, bakesLook: true) == .baked)
    #expect(TakeKind.allCases.map(\.rawValue) == ["LOG2", "OG", "RAW", "OWNLOG", "BAKED"])
}

// MARK: Sidecar

private func sidecar() -> TakeSidecar {
    var film = FilmSettings(stockID: "vision250d", printID: "vision2383")
    film.grain = 0.5
    let plan = TakePlan(mode: proRes4K, stop: .mm24, fileName: "A001_1530_24mm_LOG2.mov", usesProStorage: true,
                        recordsAudio: true, look: Look(id: "film.day250.print83", name: "Day 250", kind: .film(film)))
    return TakeSidecar(plan: plan, startedAt: halfPastThree, appBuild: "0.1.0 (12)", phoneModel: "iPhone19,2",
                       iosVersion: "27.3", calibration: .builtIn(.wide24),
                       whiteBalance: .init(request: .auto, kelvin: 5600, tint: 3))
}

@Test func sidecarSurvivesTheDisk() throws {
    var record = sidecar()
    #expect(!record.isFinished)
    #expect(try TakeSidecar(jsonData: record.jsonData()) == record)

    let frame = FrameInfo(ptsSeconds: 1, lens: .wide24, iso: 100, shutterSeconds: 1 / 48, aperture: 2.8, infoIsFromFrame: true)
    record.exposures.note(frame)
    record.result = TakeResult(plan: record.plan, startedAt: record.startedAt, durationSeconds: 10, videoFrames: 240,
                               droppedFrames: 0, failedAppends: 0, bytes: 883_000_000, firstFrame: frame, endReason: "user")
    #expect(record.isFinished)
    let data = try record.jsonData()
    #expect(try TakeSidecar(jsonData: data) == record)
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["version"] as? Int == 1)
    #expect(object["startedAt"] as? String == "2026-12-26T15:30:00Z")
}

@Test func sidecarKeepsOddReadings() throws {
    var record = sidecar()
    record.exposures = [ExposureEntry(ptsSeconds: 0, iso: .infinity, shutterSeconds: .nan, aperture: 2.8)]
    let back = try TakeSidecar(jsonData: record.jsonData())
    #expect(back.exposures[0].iso == .infinity && back.exposures[0].shutterSeconds.isNaN)
}

@Test func sidecarFromTheFutureIsRefused() throws {
    var record = sidecar()
    record.version = 2
    let data = try record.jsonData()
    #expect(throws: SidecarError.newerVersion(2)) { try TakeSidecar(jsonData: data) }
}

@Test func exposureListGrowsOnlyOnChange() {
    var list: [ExposureEntry] = []
    var frame = FrameInfo(ptsSeconds: 0, lens: .wide24, iso: 100, shutterSeconds: 1 / 48, aperture: 2.8, infoIsFromFrame: true)
    func next(_ change: (inout FrameInfo) -> Void) {
        frame.ptsSeconds += 1
        change(&frame)
        list.note(frame)
    }
    list.note(frame)
    next { _ in }
    next { $0.iso = 200 }
    next { $0.infoIsFromFrame = false }
    next { $0.aperture = 4 }
    next { $0.shutterSeconds = 1 / 96 }
    next { $0.iso = 100 }
    #expect(list.map(\.ptsSeconds) == [0, 2, 4, 5, 6])
    #expect(list.last == ExposureEntry(ptsSeconds: 6, iso: 100, shutterSeconds: 1 / 96, aperture: 4))
}

// MARK: Recording gate

private func gate(_ status: ProStorageState.Status = .ready, _ remaining: Int64 = 40_000_000_000,
                  mode: VideoMode = proRes4K, pro: Bool = true, disk: Int64 = 0, measured: Double? = nil,
                  recording: Bool = false) -> RecordGate {
    RecordGate.check(mode: mode, usesProStorage: pro,
                     storage: ProStorageState(status: status, initialBytes: 40_000_000_000, remainingBytes: remaining),
                     freeDiskBytes: disk, measuredBytesPerSecond: measured, isRecording: recording)
}

private func seconds(_ gate: RecordGate) -> Double? {
    if case .ready(let seconds) = gate { seconds } else { nil }
}

@Test func gateNeedsReservedSpace() throws {
    // 4K at 24 needs 1.77 GB for 20 seconds, so the 2 GB line decides.
    #expect(gate(.ready, 1_900_000_000) == .blocked(reason: .reservedSpaceLow, fixes: [.refill, .recordHEVC]))
    let left = try #require(seconds(gate(.ready, 2_100_000_000)))
    #expect(abs(left - 1_100_000_000 / StorageEstimate.bytesPerSecond(proRes4K)) < 1e-6)
    // At 200 MB a second, 20 seconds are 4 GB and 8 seconds are 1.6 GB.
    #expect(gate(.ready, 3_900_000_000, measured: 2e8) == .blocked(reason: .reservedSpaceLow, fixes: [.refill, .recordHEVC]))
    #expect(gate(.ready, 4_100_000_000, measured: 2e8) == .ready(seconds: 12.5))
}

@Test func gateStopsARunningTake() {
    #expect(gate(.busy, 1_000_000_000, recording: true) == .stopNow)
    #expect(seconds(gate(.busy, 1_100_000_000, recording: true)) != nil)
    #expect(gate(.busy, 1_600_000_000, measured: 2e8, recording: true) == .stopNow)
    #expect(gate(.busy, 1_800_000_000, measured: 2e8, recording: true) == .ready(seconds: 1))
    // An unreadable value is no reason to end a take.
    #expect(gate(.error, -1, recording: true) == .ready(seconds: nil))
    #expect(gate(.busy, -1, recording: true) == .ready(seconds: nil))
}

@Test func gateExplainsEachState() {
    #expect(gate(.unsupported, 0) == .blocked(reason: .unsupported, fixes: [.recordHEVC]))
    #expect(gate(.notConfigured, 0) == .blocked(reason: .notSetUp, fixes: [.openSettings, .recordHEVC]))
    #expect(gate(.error, -1) == .blocked(reason: .unreadable, fixes: [.recordHEVC]))
    #expect(gate(.ready, -1) == .blocked(reason: .unreadable, fixes: [.recordHEVC]))
    // A reservation of 40 GB can't hold 20 seconds at 3 GB a second, so refilling it wouldn't help.
    #expect(gate(measured: 3e9) == .blocked(reason: .reservedSpaceLow, fixes: [.openSettings, .recordHEVC]))
    #expect(gate(.busy) == .blocked(reason: .busy, fixes: [.wait]))
}

@Test func gateOutsideReservedSpace() {
    let hevc = VideoMode(source: .log2, width: 3840, height: 2160, rate: .fps24, codec: .hevc10)
    // The reserved space doesn't matter here, not even when it is missing.
    #expect(gate(.unsupported, 0, mode: hevc, pro: false, disk: 3_900_000_000) == .blocked(reason: .diskLow, fixes: [.freeUpSpace]))
    #expect(gate(.unsupported, 0, mode: hevc, pro: false, disk: 4_000_000_000, measured: 1e8) == .ready(seconds: 20))
    #expect(gate(mode: hevc, pro: false, disk: 2_100_000_000, measured: 1e8, recording: true) == .ready(seconds: 1))
    #expect(gate(mode: hevc, pro: false, disk: 2_000_000_000, recording: true) == .stopNow)
}

@Test func gateIgnoresAUselessRate() {
    let normal = gate()
    for rate in [0, -5, Double.nan, .infinity] { #expect(gate(measured: rate) == normal) }
    #expect(gate(measured: 1e300) == .blocked(reason: .reservedSpaceLow, fixes: [.openSettings, .recordHEVC]))
}

// MARK: Photo sidecar

private func photoSidecar(_ mode: PhotoMode = .proRAW48, wantsFinished: Bool = true) -> PhotoSidecar {
    let frame = FrameInfo(ptsSeconds: 12.5, lens: .wide24, iso: 1600, shutterSeconds: 1.0 / 30, aperture: 1.48, infoIsFromFrame: true)
    return PhotoSidecar(fileName: "P0001_1530_24mm.dng", mode: mode, stop: .mm24, takenAt: halfPastThree, width: 8064, height: 6048,
                        requested: ExposureRequest(shutterSeconds: .manual(1.0 / 60), iso: .manual(200)), frame: frame,
                        wasExposureChanged: true, whiteBalance: .init(request: .manual(kelvin: 5600, tint: 3), kelvin: 5600, tint: 3),
                        look: Look(id: "film.portrait400.print83", name: "Portrait 400",
                                   kind: .film(FilmSettings(stockID: "portra400", printID: "vision2383"))),
                        seed: 7, wantsFinished: wantsFinished, appBuild: "0.1.0 (12)", phoneModel: "iPhone19,2", iosVersion: "27.3.0")
}

@Test func photoSidecarKeepsBothExposures() throws {
    let record = photoSidecar()
    let back = try PhotoSidecar(jsonData: record.jsonData())
    #expect(back == record)
    #expect(back.requested.iso == .manual(200) && back.frame.iso == 1600 && back.seed == 7)

    var newer = record
    newer.version = 2
    let data = try newer.jsonData()
    #expect(throws: SidecarError.newerVersion(2)) { try PhotoSidecar(jsonData: data) }
}

@Test func aPhotoWaitsUntilItIsFinishedAtFullSize() {
    var record = photoSidecar()
    #expect(record.needsFinishing)
    record.finished = .init(fileName: "a.heic", look: record.look, madeAt: halfPastThree, seconds: 2, isHalfSize: true)
    #expect(record.needsFinishing)
    record.finished?.isHalfSize = false
    #expect(!record.needsFinishing)
    // A crop picked in the viewer, and then the full picture again.
    record.framing = .r239
    #expect(record.needsFinishing)
    record.framing = nil
    #expect(!record.needsFinishing)
    // Another look picked in the viewer, which must survive a restart.
    record.look = nil
    #expect(record.needsFinishing)
    #expect(!photoSidecar(.heif48, wantsFinished: false).needsFinishing)
}
