import Foundation

/// What photo mode says about exposure, and when.
public enum PhotoNotes {
    /// Under this, a manual exposure counts as dark.
    public static let darkMeterEV = -1.5

    /// After a photo that iOS exposed in its own way: "iOS changed your shutter to 1/30 and ISO to 1600. Use 12 RAW to keep
    /// your values." Names only what was set by hand and not kept. nil = everything was.
    public static func exposureChanged(requested: ExposureRequest, taken: FrameInfo, offers12RAW: Bool) -> String? {
        var changes: [String] = []
        if !ExposureRequest(shutterSeconds: requested.shutterSeconds).wasKept(shutterSeconds: taken.shutterSeconds, iso: taken.iso) {
            changes.append("shutter to \(DialLabel.time(seconds: taken.shutterSeconds))")
        }
        if !ExposureRequest(iso: requested.iso).wasKept(shutterSeconds: taken.shutterSeconds, iso: taken.iso) {
            changes.append("ISO to \(DialLabel.iso(taken.iso))")
        }
        guard !changes.isEmpty else { return nil }
        let advice = offers12RAW ? " Use \(PhotoMode.bayer12.title) to keep your values." : ""
        return "iOS changed your \(changes.joined(separator: " and "))." + advice
    }

    /// Before a photo: iOS is most likely to expose the 48 MP modes in its own way now.
    public static let darkHint = "It’s dark, so iOS may change shutter and ISO at 48 MP. \(PhotoMode.bayer12.title) keeps your values."

    /// ISO on auto and at its end, or set by hand and more than 1.5 stops under what the meter wants.
    public static func isDark(exposure: ExposureRequest, readout: CameraReadout, isoRange: ClosedRange<Double>) -> Bool {
        if exposure.iso == .auto { return readout.iso >= isoRange.upperBound * 0.95 }
        return readout.meterOffsetEV < darkMeterEV
    }

    /// 48 and 200 mm are crops, which plain RAW doesn't have.
    public static func leftTheCrop(from stop: FocalStop, to base: FocalStop) -> String {
        "\(PhotoMode.bayer12.title) always keeps the whole sensor, so \(stop.rawValue) mm is \(base.rawValue) mm now."
    }
}
