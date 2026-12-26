import Foundation
import Testing
@testable import CamCore

private let readout = CameraReadout(aperture: 1.8, shutterSeconds: 1 / 48, iso: 200, lensPosition: 0.4,
                                    kelvin: 5600, tint: 0, meterOffsetEV: 0, isFocusing: false)
private let auto = ExposureRequest()

@Test func exposureKeepsWhatTheCameraAccepts() {
    let wanted = ExposureRequest(aperture: .manual(2.8))
    let result = resolveExposure(wanted, readout: readout, lastAccepted: auto) { _ in true }
    #expect(result == ExposureResolution(request: wanted))
    let allAuto = resolveExposure(auto, readout: readout, lastAccepted: wanted) { _ in Issue.record("no question needed"); return false }
    #expect(allAuto.request == auto && !allAuto.wasRefused)
}

@Test func exposureTurnsValuesManualInOrder() {
    let wanted = ExposureRequest(aperture: .manual(2.8))
    let needsISO = resolveExposure(wanted, readout: readout, lastAccepted: auto) { $0.iso != .auto }
    #expect(needsISO.madeManual == [.iso] && needsISO.request.iso == .manual(200))
    #expect(needsISO.request.shutterSeconds == .auto)
    let needsAll = resolveExposure(wanted, readout: readout, lastAccepted: auto) { $0.isFullyManual }
    #expect(needsAll.madeManual == [.shutter, .iso] && needsAll.request.shutterSeconds == .manual(1 / 48))
}

@Test func exposureGivesUpTheIrisWhenAllManualIsRefused() {
    let wanted = ExposureRequest(aperture: .manual(2.8), shutterSeconds: .manual(1 / 48), iso: .manual(100))
    let result = resolveExposure(wanted, readout: readout, lastAccepted: auto) { !$0.isFullyManual }
    #expect(result.madeAuto == [.iris] && result.madeManual.isEmpty && !result.wasRefused)
    #expect(result.request.shutterSeconds == .manual(1 / 48) && result.request.iso == .manual(100))
    // Only shutter and ISO by hand is accepted: an iris request ends there too, and says so.
    let iris = resolveExposure(ExposureRequest(aperture: .manual(4)), readout: readout, lastAccepted: auto) {
        $0.aperture == .auto && $0.iso != .auto && $0.shutterSeconds != .auto
    }
    #expect(iris.madeAuto == [.iris] && iris.madeManual == [.shutter, .iso])
}

@Test func exposureKeepsTheLastStateWhenEverythingIsRefused() {
    let last = ExposureRequest(shutterSeconds: .manual(1 / 96), iso: .manual(400))
    for wanted in [ExposureRequest(aperture: .manual(2)), ExposureRequest(shutterSeconds: .manual(1 / 24)),
                   ExposureRequest(iso: .manual(100)), ExposureRequest(shutterSeconds: .manual(1 / 24), iso: .manual(100))] {
        var asked: [ExposureRequest] = []
        let result = resolveExposure(wanted, readout: readout, lastAccepted: last) { asked.append($0); return false }
        #expect(result == ExposureResolution(request: last, wasRefused: true))
        #expect(asked.count <= 5 && Set(asked).count == asked.count)
    }
}

@Test func frameDecodeMatchesKnownValues() {
    func near(_ a: (Double, Double, Double), _ b: Double, _ tolerance: Double) -> Bool {
        abs(a.0 - b) < tolerance && abs(a.1 - b) < tolerance && abs(a.2 - b) < tolerance
    }
    // Middle grey in Apple Log 2: 10-bit code 492.
    #expect(near(FrameColour.appleLog2.linearRec2020(y: 491.73, cb: 512, cr: 512), 0.18, 0.0005))
    // The general formula agrees with the Log 2 one.
    let a = FrameColour.appleLog2.nonlinearRGB(y: 600, cb: 480, cr: 560), b = rgbCode(y: 600, cb: 480, cr: 560)
    #expect(abs(a.0 - b.r) < 1e-4 && abs(a.1 - b.g) < 1e-4 && abs(a.2 - b.b) < 1e-4)
    // White stays white in every tagging, 8-bit full range and video range.
    for primaries in [FrameColour.Primaries.displayP3, .rec709, .rec2020] {
        for matrix in [FrameColour.Matrix.bt601, .bt709, .bt2020] {
            let full = FrameColour(transfer: .sRGB, primaries: primaries, matrix: matrix, isFullRange: true, bitDepth: 8)
            #expect(near(full.linearRec2020(y: 255, cb: 128, cr: 128), 1, 1e-4))
            let video = FrameColour(transfer: .rec709, primaries: primaries, matrix: matrix, isFullRange: false, bitDepth: 10)
            #expect(near(video.linearRec2020(y: 940, cb: 512, cr: 512), 1, 1e-4))
        }
    }
    let hlg = FrameColour(transfer: .hlg, primaries: .rec2020, matrix: .bt2020, isFullRange: false, bitDepth: 10)
    #expect(near(hlg.linearRec2020(y: 721, cb: 512, cr: 512), 1, 1e-3))
    // Pure P3 red, sRGB curve, BT.601 matrix: Y 76.245, Cb 84.97, Cr 255.5.
    let red = FrameColour.untagged.linearRec2020(y: 76.245, cb: 84.972, cr: 255.5)
    #expect(abs(red.0 - 0.7538) < 0.002 && abs(red.1 - 0.0457) < 0.002 && abs(red.2 + 0.0012) < 0.002)
}

@Test func diagnosticsRoundTrip() throws {
    let format = FormatRecord(lens: .wide24, width: 3840, height: 2160, pixelFormat: "x422", minFPS: 1, maxFPS: 120,
                              colorSpaces: ["appleLog2"], isoMin: 55, isoMax: 5280, apertureMin: 1.48, apertureMax: 4,
                              apertureStops: [1.48, 1.8, 2.8, 4], shutterMin: 0.00002, shutterMax: 0.04, binned: false,
                              photoSizes: ["4032x3024"], zoomBeforeUpscale: 2, stabilization: ["off"])
    let all = CameraDiagnostics(layout: "singleStream", hardwareCost: 0.6, videoCodecs: ["apch"], outputPixelFormats: ["x422"],
                                droppedFrames: 0, framesCarryExif: true, formats: [format])
    #expect(try JSONDecoder().decode(CameraDiagnostics.self, from: JSONEncoder().encode(all)) == all)
}
