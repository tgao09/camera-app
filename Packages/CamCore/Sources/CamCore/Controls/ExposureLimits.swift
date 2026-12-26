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
}
