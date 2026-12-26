import CamCore
import Testing

private func frame(shutter: Double, iso: Double) -> FrameInfo {
    FrameInfo(ptsSeconds: 0, lens: .wide24, iso: iso, shutterSeconds: shutter, aperture: 1.48, infoIsFromFrame: true)
}

private func readout(iso: Double = 100, meter: Double = 0) -> CameraReadout {
    CameraReadout(aperture: 1.48, shutterSeconds: 1.0 / 60, iso: iso, lensPosition: 0.5, kelvin: 5600, tint: 0,
                  meterOffsetEV: meter, isFocusing: false)
}

@Test func theNoteNamesOnlyWhatWasChanged() {
    let both = ExposureRequest(shutterSeconds: .manual(1.0 / 125), iso: .manual(200))
    #expect(PhotoNotes.exposureChanged(requested: both, taken: frame(shutter: 1.0 / 30, iso: 1600), offers12RAW: true)
        == "iOS changed your shutter to 1/30 and ISO to 1600. Use 12 RAW to keep your values.")
    #expect(PhotoNotes.exposureChanged(requested: both, taken: frame(shutter: 1.0 / 125, iso: 1600), offers12RAW: false)
        == "iOS changed your ISO to 1600.")
    #expect(PhotoNotes.exposureChanged(requested: both, taken: frame(shutter: 1.0 / 125, iso: 204), offers12RAW: true) == nil)
    // What was on auto can't be changed.
    let shutterOnly = ExposureRequest(shutterSeconds: .manual(1.0 / 125))
    #expect(PhotoNotes.exposureChanged(requested: shutterOnly, taken: frame(shutter: 1.0 / 30, iso: 1600), offers12RAW: false)
        == "iOS changed your shutter to 1/30.")
}

@Test func darknessIsTheEndOfISOOrALowMeter() {
    let range = 55.0...5280
    func isDark(_ exposure: ExposureRequest, _ readout: CameraReadout) -> Bool {
        PhotoNotes.isDark(exposure: exposure, readout: readout, isoRange: range)
    }
    #expect(!isDark(ExposureRequest(), readout(iso: 3000, meter: -2)))      // auto still has room and is on its way
    #expect(isDark(ExposureRequest(), readout(iso: 5270)))
    let manual = ExposureRequest(shutterSeconds: .manual(1.0 / 60), iso: .manual(5280))
    #expect(!isDark(manual, readout(iso: 5280, meter: -1.5)))
    #expect(isDark(manual, readout(iso: 5280, meter: -1.6)))
}
