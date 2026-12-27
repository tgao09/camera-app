import Foundation
import Testing
@testable import CamCore

private func record(_ pixelFormat: String, _ width: Int, _ height: Int, max: Double) -> FormatRecord {
    FormatRecord(lens: .wide24, width: width, height: height, pixelFormat: pixelFormat, minFPS: 1, maxFPS: max,
                 colorSpaces: ["appleLog2"], isoMin: 55, isoMax: 5280, apertureMin: 1.48, apertureMax: 4, apertureStops: [1.48],
                 shutterMin: 0.0001, shutterMax: 1, binned: false, photoSizes: [], zoomBeforeUpscale: 2, stabilization: [])
}

@Test func highRatesComeOnlyFromTheFormats() {
    let formats = [record("x422", 3840, 2160, max: 30), record("x422", 3840, 2160, max: 120), record("btp2", 4224, 3024, max: 60),
                   record("x420", 3840, 2160, max: 120)]
    let modes = FormatChoice.driveModes(in: formats)
    #expect(modes.map(\.shortText) == ["4K 60 Log 2 LT", "4K 100 Log 2 LT", "4K 120 Log 2 LT", "4:3 60 RAW"])
    #expect(modes.allSatisfy { $0.needsDrive })
    #expect(FormatChoice.driveModes(in: [formats[0], formats[3]]).isEmpty)
    // Nothing for the phone alone changes.
    #expect(!FormatChoice.videoModes(in: formats).contains { $0.needsDrive })
}

@Test func theCodecDecidesInsideThePhone() {
    #expect(RecordPlace.place(for: .proRes422HQ, wanted: .drive, hasDrive: true) == .drive)
    #expect(RecordPlace.place(for: .hevc10, wanted: .drive, hasDrive: true) == .drive)
    #expect(RecordPlace.place(for: .proRes422HQ, wanted: .drive, hasDrive: false) == .fast)
    #expect(RecordPlace.place(for: .hevc10, wanted: .drive, hasDrive: false) == .phone)
    #expect(RecordPlace.place(for: .proResRAW, wanted: .phone, hasDrive: true) == .fast)
}

@Test func aFastDriveTakeKeepsEnoughRoom() {
    let mode = FormatChoice.standardMode(.log2, rate: FrameRate(frames: 120), codec: .proRes422HQ)
    let rate = StorageEstimate.bytesPerSecond(mode)
    let none = ProStorageState(status: .unsupported, initialBytes: 0, remainingBytes: 0)
    func gate(_ seconds: Double, recording: Bool = false) -> RecordGate {
        RecordGate.check(mode: mode, usesProStorage: false, storage: none, freeDiskBytes: Int64(seconds * rate), isDrive: true,
                         isRecording: recording)
    }
    #expect(gate(19) == .blocked(reason: .driveLow, fixes: [.recordToPhone]))
    if case .ready(let seconds?) = gate(28) { #expect(abs(seconds - 20) < 0.01) } else { Issue.record("not ready") }
    #expect(gate(7.9, recording: true) == .stopNow)
}

@Test func theDetailsNameTheFileOnTheDrive() throws {
    let url = URL(fileURLWithPath: "/private/var/mobile/T7/DCIM/100APPLE/IMG_0001.MOV")
    let file = DriveFile(driveID: "1", driveName: "T7", url: url, bookmark: Data([1, 2]))
    #expect(file.path == "DCIM/100APPLE/IMG_0001.MOV")
    let plan = TakePlan(mode: FormatChoice.standardMode(.log2), stop: .mm24, fileName: "A001_1530_24mm_LOG2.mov",
                        usesProStorage: false, recordsAudio: true)
    var details = TakeSidecar(plan: plan, startedAt: Date(timeIntervalSince1970: 0), appBuild: "", phoneModel: "", iosVersion: "",
                              calibration: nil, whiteBalance: .init(request: .auto, kelvin: 5600, tint: 0), drive: file)
    #expect(try TakeSidecar(jsonData: details.jsonData()).drive == file)
    details.drive = nil
    #expect(try TakeSidecar(jsonData: details.jsonData()).drive == nil)
}

@Test func theModeSheetNamesTheDrive() {
    let none = ProStorageState(status: .unsupported, initialBytes: 0, remainingBytes: 0)
    func text(_ free: Int64?) -> String {
        FormatChoice.standardMode(.log2, codec: .proRes422HQ).spaceText(storage: none, freeDiskBytes: free, measuredBytesPerSecond: nil, onDrive: true)
    }
    #expect(text(40_000_000_000) == "5.3 GB a minute, 7 min on the drive")
    #expect(text(1_000_000_000) == "5.3 GB a minute. The drive is almost full.")
    #expect(text(nil) == "5.3 GB a minute")
}
