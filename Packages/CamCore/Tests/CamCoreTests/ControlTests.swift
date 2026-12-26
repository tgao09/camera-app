import Foundation
import Testing
@testable import CamCore

private func lens(iris: ClosedRange<Double> = 1.48...4, stops: [Double] = [1.48, 1.8, 2.8, 4],
                  iso: ClosedRange<Double> = 55...5280, shutter: ClosedRange<Double> = 0.00002...0.0417) -> LensCapabilities {
    LensCapabilities(lens: .wide24, apertureStops: stops, apertureRange: iris, isoRange: iso, shutterRange: shutter,
                     maxZoomBeforeUpscale: 2, supportsManualFocus: true, videoModes: [], photoModes: [])
}
private func video(_ rate: FrameRate) -> CaptureMode {
    .video(VideoMode(source: .log2, width: 3840, height: 2160, rate: rate, codec: .proRes422HQ))
}
private let readout = CameraReadout(aperture: 1.78, shutterSeconds: 1 / 60, iso: 137, lensPosition: 0.42,
                                    kelvin: 4870, tint: -6, meterOffsetEV: 0, isFocusing: false)

// MARK: Dial scales

@Test func irisScaleHasTheLensLimitsAtItsEnds() {
    let scale = DialScale.iris(lens())
    #expect(scale.entries.map(\.label) == ["f/1.48", "f/1.6", "f/1.8", "f/2", "f/2.2", "f/2.5", "f/2.8", "f/3.2", "f/3.5", "f/4"])
    #expect(scale.entries.filter(\.isMajor).map(\.label) == ["f/1.48", "f/2", "f/2.8", "f/4"])
    #expect(scale.entries.first?.value == 1.48 && scale.entries.last?.value == 4)
    // A fixed iris, as the device reports it in 32-bit floats.
    let fixed = Double(Float(2.2))
    #expect(DialScale.iris(lens(iris: fixed...fixed, stops: [fixed])).entries.map(\.label) == ["f/2.2"])
}

@Test func videoShutterScaleShowsAngles() {
    let scale = DialScale.shutter(lens(), mode: video(.fps24))
    #expect(scale.entries.map(\.label) == ["11.25°", "22.5°", "45°", "72°", "90°", "120°", "144°", "172.8°", "180°", "216°", "270°", "360°"])
    let half = scale.entries[8]
    #expect(abs(half.value - 1 / 48) < 1e-12 && half.otherLabel == "1/48" && half.isMajor)
    #expect(scale.entries[7].otherLabel == "1/50")
    // 180° at 23.976 is also written 1/48.
    let ntsc = DialScale.shutter(lens(), mode: video(FrameRate(frames: 24000, seconds: 1001)))
    #expect(ntsc.entries[8].otherLabel == "1/48")
}

@Test func videoShutterScaleIsCutToTheLens() {
    // 360° at 24 is 0.04167 s. A limit rounded to microseconds still allows it, a shorter one doesn't.
    let full = DialScale.shutter(lens(shutter: 0.00002...0.041666), mode: video(.fps24)).entries.last
    #expect(full?.label == "360°" && full?.value == 0.041666)
    #expect(DialScale.shutter(lens(shutter: 0.00002...0.04), mode: video(.fps24)).entries.last?.label == "270°")
    #expect(DialScale.shutter(lens(shutter: 0.002...0.0417), mode: video(.fps24)).entries.first?.label == "22.5°")
    // Never empty, even if no usual angle fits.
    let odd = DialScale.shutter(lens(shutter: 0.00002...0.00003), mode: video(.fps24))
    #expect(odd.entries.count == 1 && abs(odd.entries[0].value - 0.00003) < 1e-12)
}

@Test func photoShutterScaleShowsTimes() {
    let scale = DialScale.shutter(lens(shutter: (1.0 / 50000)...1), mode: .photo(.proRAW48))
    let labels = scale.entries.map(\.label)
    #expect(labels.first == "1/50000" && labels.last == "1 s")
    #expect(labels.suffix(9) == ["1/6", "1/5", "1/4", "0.3 s", "0.4 s", "0.5 s", "0.6 s", "0.8 s", "1 s"])
    #expect(["1/8000", "1/125", "1/60"].allSatisfy(labels.contains))
    let major = scale.entries.filter(\.isMajor).map(\.label)
    #expect(["1/8000", "1/250", "1/125", "1/60", "1/30", "1/15", "1/8", "1/4", "0.5 s"].allSatisfy(major.contains))
    #expect(!major.contains("1/100"))
    #expect(scale.entries.first { $0.label == "1/60" }?.otherLabel == "180°")
}

@Test func isoScaleHasThirdStops() {
    let labels = DialScale.iso(lens()).entries.map(\.label)
    #expect(labels == ["55", "64", "80", "100", "125", "160", "200", "250", "320", "400", "500", "640", "800", "1000",
                       "1250", "1600", "2000", "2500", "3200", "4000", "5000", "5280"])
    let major = DialScale.iso(lens()).entries.filter(\.isMajor).map(\.label)
    #expect(major == ["55", "100", "200", "400", "800", "1600", "3200", "5280"])
}

@Test func focusAndWhiteBalanceScales() {
    let focus = DialScale.focus.entries
    #expect(focus.count == 201 && focus.first?.value == 0 && focus.last?.value == 1)
    #expect(focus.filter(\.isMajor).map(\.label) == ["0.00", "0.10", "0.20", "0.30", "0.40", "0.50", "0.60", "0.70", "0.80", "0.90", "1.00"])
    #expect(focus[84].label == "0.42" && focus[85].label == "0.425")
    let white = DialScale.whiteBalance.entries
    #expect(white.count == 76 && white.first?.label == "2500K" && white.last?.label == "10000K")
    #expect(DialScale.tint.entries.count == 101 && DialScale.tint.entries[56].label == "+6" && DialScale.tint.entries[44].label == "-6")
    #expect(DialLabel.angle(degrees: 179.99) == "180°" && DialLabel.angle(degrees: 172.8) == "172.8°")
    #expect(white[31].value == 5600 && !white[31].isMajor && white[30].isMajor)
}

@Test func everyScaleRisesAndHasUniqueLabels() {
    let scales = [DialScale.iris(lens()), .iso(lens()), .shutter(lens(), mode: video(.fps24)),
                  .shutter(lens(shutter: 0.00001...30), mode: .photo(.bayer12)),
                  .shutter(lens(shutter: 0.001...0.29), mode: .photo(.bayer12)), .iso(lens(iso: 24.51...3000)),
                  .focus, .whiteBalance, .tint]
    for scale in scales {
        #expect(zip(scale.entries, scale.entries.dropFirst()).allSatisfy { $0.value < $1.value })
        #expect(Set(scale.entries.map(\.label)).count == scale.entries.count)
    }
}

@Test func nearestEntryIsFoundInStops() {
    let iso = DialScale.iso(lens())
    #expect(iso.entries[iso.nearestIndex(to: 137)].label == "125")
    #expect(iso.nearestIndex(to: 1) == 0 && iso.nearestIndex(to: 99999) == iso.entries.count - 1)
    #expect(iso.nearestIndex(to: 0) == 0 && iso.nearestIndex(to: .nan) == 0)
    // 1122 is nearer to 1000 in plain numbers, but nearer to 1250 in stops.
    #expect(iso.entries[iso.nearestIndex(to: 1122)].label == "1250")
    #expect(DialScale.focus.nearestIndex(to: 0.4213) == 84)
}

// MARK: Exposure logic

@Test func settingChangesOneControl() {
    let start = ExposureRequest(aperture: .manual(2.8), biasEV: 0.5)
    #expect(ExposureLogic.setting(.iso, to: .manual(200), in: start)
        == ExposureRequest(aperture: .manual(2.8), iso: .manual(200), biasEV: 0.5))
    #expect(ExposureLogic.setting(.iris, to: .auto, in: start) == ExposureRequest(biasEV: 0.5))
    #expect(ExposureLogic.setting(.shutter, to: .manual(0.01), in: start).shutterSeconds == .manual(0.01))
}

@Test func leavingAutoKeepsThePicture() {
    var request = ExposureRequest()
    for control in ExposureControl.allCases {
        request = ExposureLogic.toggleAuto(control, in: request, readout: readout)
    }
    #expect(request == ExposureRequest(aperture: .manual(1.78), shutterSeconds: .manual(1 / 60), iso: .manual(137)))
    #expect(ExposureLogic.toggleAuto(.iris, in: request, readout: readout).aperture == .auto)

    #expect(ExposureLogic.toggleAuto(FocusRequest.continuous, readout: readout) == .manual(0.42))
    #expect(ExposureLogic.toggleAuto(FocusRequest.point(UnitPoint2(x: 0, y: 1)), readout: readout) == .manual(0.42))
    #expect(ExposureLogic.toggleAuto(FocusRequest.manual(0.1), readout: readout) == .continuous)
    #expect(ExposureLogic.toggleAuto(WhiteBalanceRequest.auto, readout: readout) == .manual(kelvin: 4870, tint: -6))
    #expect(ExposureLogic.toggleAuto(WhiteBalanceRequest.lockCurrent, readout: readout) == .auto)
}

@Test func frameRateKeepsTheAngle() throws {
    let half = ExposureRequest(shutterSeconds: .manual(1 / 48), iso: .manual(100))
    let faster = ExposureLogic.changingFrameRate(half, from: .fps24, to: FrameRate(frames: 30))
    #expect(abs(try #require(faster.shutterSeconds.manualValue) - 1 / 60) < 1e-12 && faster.iso == .manual(100))
    #expect(ExposureLogic.changingFrameRate(ExposureRequest(), from: .fps24, to: FrameRate(frames: 30)) == ExposureRequest())
}
