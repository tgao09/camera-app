import Foundation
import Testing
@testable import CamCore

private func format(_ width: Int, _ height: Int, _ pixelFormat: String, maxFPS: Double = 30,
                    spaces: [String] = ["appleLog2"], binned: Bool = false, photos: [String] = []) -> FormatRecord {
    FormatRecord(lens: .wide24, width: width, height: height, pixelFormat: pixelFormat, minFPS: 1, maxFPS: maxFPS,
                 colorSpaces: spaces, isoMin: 55, isoMax: 5280, apertureMin: 1.48, apertureMax: 4, apertureStops: [1.48, 4],
                 shutterMin: 0.00002, shutterMax: 1, binned: binned, photoSizes: photos, zoomBeforeUpscale: 2,
                 stabilization: ["off"])
}

private let formats = [
    format(3840, 2160, "x422", maxFPS: 120),
    format(3840, 2160, "x422", maxFPS: 60, binned: true),
    format(3840, 2160, "x422", maxFPS: 60),
    format(3840, 2160, "x422", maxFPS: 30, spaces: ["sRGB", "HLG_BT2020"]),
    format(3840, 2160, "x420", maxFPS: 60),
    format(1920, 1440, "x422", maxFPS: 60),
    format(4224, 3024, "btp2", maxFPS: 60, spaces: ["sRGB"]),
    format(4032, 3024, "420f", spaces: ["sRGB", "P3_D65"], photos: ["4032x3024"]),
    format(4032, 3024, "420f", spaces: ["sRGB", "P3_D65"], photos: ["4032x3024", "8064x6048"]),
    format(3840, 2160, "420f", spaces: ["sRGB", "P3_D65"], photos: ["8064x6048"]),
]

@Test func logFormatIsTheSlowestThatIsFastEnoughAndUnbinned() {
    #expect(FormatChoice.index(for: .video(FormatChoice.standardMode(.log2)), in: formats) == 2)
    let fast = FormatChoice.standardMode(.log2, rate: FrameRate(frames: 100))
    #expect(FormatChoice.index(for: .video(fast), in: formats) == 0)
    let tooFast = FormatChoice.standardMode(.log2, rate: FrameRate(frames: 240))
    #expect(FormatChoice.index(for: .video(tooFast), in: formats) == nil)
}

@Test func eachModeFindsItsPixelFormat() {
    #expect(FormatChoice.index(for: .video(FormatChoice.standardMode(.log2, codec: .hevc10)), in: formats) == 4)
    #expect(FormatChoice.index(for: .video(FormatChoice.standardMode(.log2OpenGate)), in: formats) == 5)
    #expect(FormatChoice.index(for: .video(FormatChoice.standardMode(.rawOpenGate)), in: formats) == 6)
    #expect(FormatChoice.index(for: .video(FormatChoice.standardMode(.ownLogOpenGate)), in: formats) == 6)
    // 4:3 with the largest photo, for the small RAW too.
    for photo in PhotoMode.allCases { #expect(FormatChoice.index(for: .photo(photo), in: formats) == 8) }
}

/// As on the iPhone 18 Pro: its x420 formats have no Log 2, but the video output hands the frames of x422 out as x420.
@Test func hevcTakesTheProResFormatWhenItHasNoneOfItsOwn() {
    let hevc = CaptureMode.video(FormatChoice.standardMode(.log2, codec: .hevc10))
    var phone = formats
    phone[4] = format(3840, 2160, "x420", maxFPS: 60, spaces: ["HLG_BT2020"])
    #expect(FormatChoice.index(for: hevc, in: phone) == 2)
    #expect(FormatChoice.index(for: hevc, in: [phone[4]]) == nil)
}

@Test func onlyOfferedModesAreListed() {
    let modes = FormatChoice.videoModes(in: formats)
    #expect(modes.count == 40)
    #expect(modes.count { $0.source == .ownLogOpenGate } == 10)      // `OwnLogOffer` decides who sees them
    #expect(FormatChoice.videoModes(in: [formats[3]]).isEmpty)
    #expect(FormatChoice.photoModes(in: [formats[7]]) == [.bayer12])
    #expect(FormatChoice.photoModes(in: formats) == PhotoMode.allCases)
}

@Test func nearestModeKeepsTheKindBeforeTheRate() {
    let modes = FormatChoice.videoModes(in: formats)
    let wanted = FormatChoice.standardMode(.log2OpenGate, rate: FrameRate(frames: 48))
    #expect(FormatChoice.nearest(to: wanted, in: modes) == FormatChoice.standardMode(.log2OpenGate, rate: FrameRate(frames: 30)))
    #expect(FormatChoice.nearest(to: modes[3], in: modes) == modes[3])
    #expect(FormatChoice.nearest(to: wanted, in: []) == nil)
}

@Test func onlyTheNewestRequestWaits() throws {
    var gate = NewestOnly<Int>()
    let firstTicket = gate.submit(1)
    let first = try #require(firstTicket)
    #expect(gate.submit(2) == nil)
    #expect(gate.submit(3) == nil)
    #expect(gate.landed(first) == 3)
    #expect(gate.landed(first) == nil)
    let secondTicket = gate.submit(3)
    let second = try #require(secondTicket)
    #expect(gate.landed(second) == nil)
}

@Test func aResetGateIgnoresOldTickets() throws {
    var gate = NewestOnly<Int>()
    let oldTicket = gate.submit(1)
    let old = try #require(oldTicket)
    _ = gate.submit(2)
    gate.reset()
    let newTicket = gate.submit(3)
    let new = try #require(newTicket)
    #expect(gate.submit(4) == nil)
    #expect(!gate.isInFlight(old))
    #expect(gate.landed(old) == nil)
    #expect(gate.landed(new) == 4)
}

@Test func exposureStaysInsideTheLensAndTheFrame() {
    let lens = LensCapabilities(lens: .wide24, apertureStops: [1.48, 4], apertureRange: 1.48...4, isoRange: 55...5280,
                                shutterRange: 0.00002...1, maxZoomBeforeUpscale: 2, supportsManualFocus: true,
                                videoModes: [], photoModes: [])
    let wild = ExposureRequest(aperture: .manual(1), shutterSeconds: .manual(0.5), iso: .manual(.nan), biasEV: 1)
    #expect(wild.clamped(to: lens, longestShutter: 1.0 / 24)
        == ExposureRequest(aperture: .manual(1.48), shutterSeconds: .manual(1.0 / 24), iso: .manual(55), biasEV: 1))
    #expect(wild.clamped(to: lens).shutterSeconds == .manual(0.5))
    #expect(ExposureRequest().clamped(to: lens) == ExposureRequest())
}

// MARK: Photos

@Test func aMissingPhotoModeNamesTheNearest() {
    #expect(FormatChoice.nearest(to: .proRAW48, in: PhotoMode.allCases) == .proRAW48)
    #expect(FormatChoice.nearest(to: .proRAW48, in: [.heif48, .bayer12]) == .bayer12)
    #expect(FormatChoice.nearest(to: .heif48, in: [.bayer12, .proRAW48]) == .proRAW48)
    #expect(FormatChoice.nearest(to: .bayer12, in: [.heif48]) == .heif48)
    #expect(FormatChoice.nearest(to: .bayer12, in: []) == nil)
}

@Test func eachPhotoModeAsksForItsOwnSize() {
    let sizes = [4032 * 3024, 5712 * 4284, 8064 * 6048]
    #expect(FormatChoice.photoSizeIndex(for: .bayer12, in: sizes) == 0)
    #expect(FormatChoice.photoSizeIndex(for: .proRAW48, in: sizes) == 2)
    #expect(FormatChoice.photoSizeIndex(for: .heif48, in: sizes.reversed()) == 0)
    #expect(FormatChoice.photoSizeIndex(for: .proRAW48, in: [4032 * 3024, 5712 * 4284]) == nil)
}

@Test func onlyAValueSetByHandCanBeChanged() {
    let manual = ExposureRequest(shutterSeconds: .manual(1.0 / 60), iso: .manual(200))
    #expect(manual.wasKept(shutterSeconds: 1.0 / 60, iso: 200))
    #expect(manual.wasKept(shutterSeconds: 0.0170, iso: 209))
    #expect(!manual.wasKept(shutterSeconds: 1.0 / 30, iso: 200))
    #expect(!manual.wasKept(shutterSeconds: 1.0 / 60, iso: 220))
    #expect(ExposureRequest(iso: .manual(200)).wasKept(shutterSeconds: 1, iso: 200))
    #expect(ExposureRequest().wasKept(shutterSeconds: 1, iso: 5000))
}

@Test func theGateIsIdleOnlyWhenEverythingLanded() throws {
    var gate = NewestOnly<Int>()
    #expect(gate.isIdle)
    let firstTicket = gate.submit(1)
    let first = try #require(firstTicket)
    #expect(!gate.isIdle)
    #expect(gate.landed(first) == nil)
    #expect(gate.isIdle)
}
