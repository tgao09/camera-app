import Foundation

extension ExposureRequest {
    /// Moves every manual value into what the lens can do. `longestShutter` is the frame time in video:
    /// a longer shutter would make iOS stretch the frame and change the frame rate.
    public func clamped(to capabilities: LensCapabilities, longestShutter: Double? = nil) -> ExposureRequest {
        func limit(_ setting: Setting<Double>, _ range: ClosedRange<Double>) -> Setting<Double> {
            guard let value = setting.manualValue else { return .auto }
            // A value that isn't a number would get past min and max.
            return .manual(value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : range.lowerBound)
        }
        let shortest = capabilities.shutterRange.lowerBound
        let longest = max(shortest, min(capabilities.shutterRange.upperBound, longestShutter ?? .infinity))
        var result = self
        result.aperture = limit(aperture, capabilities.apertureRange)
        result.shutterSeconds = limit(shutterSeconds, shortest...longest)
        result.iso = limit(iso, capabilities.isoRange)
        return result
    }

    /// Whether a photo was taken with the shutter and ISO set by hand. iOS may choose others for its 48 MP photos.
    /// Up to 5% is rounding. What was on auto can't be wrong.
    public func wasKept(shutterSeconds taken: Double, iso takenISO: Double) -> Bool {
        func isClose(_ wanted: Setting<Double>, _ actual: Double) -> Bool {
            guard let value = wanted.manualValue else { return true }
            return abs(actual - value) <= value * 0.05 + 1e-12
        }
        return isClose(shutterSeconds, taken) && isClose(iso, takenISO)
    }
}
