import Foundation

public enum Setting<Value: Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
    case auto
    case manual(Value)
    public var manualValue: Value? {
        if case .manual(let value) = self { value } else { nil }
    }
}

public struct ExposureRequest: Codable, Hashable, Sendable {
    public var aperture: Setting<Double>        // f-number
    public var shutterSeconds: Setting<Double>
    public var iso: Setting<Double>
    public var biasEV: Double                   // ignored when nothing is auto
    public init(aperture: Setting<Double> = .auto, shutterSeconds: Setting<Double> = .auto,
                iso: Setting<Double> = .auto, biasEV: Double = 0) {
        self.aperture = aperture
        self.shutterSeconds = shutterSeconds
        self.iso = iso
        self.biasEV = biasEV
    }
    public var isFullyManual: Bool {
        aperture.manualValue != nil && shutterSeconds.manualValue != nil && iso.manualValue != nil
    }
}

/// 0...1 in the camera's own space: (0,0) top left with the phone in landscape, home side right.
public struct UnitPoint2: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public enum FocusRequest: Codable, Hashable, Sendable {
    case continuous
    case point(UnitPoint2)
    case manual(Double)         // lens position, 0 near ... 1 far
}

public enum WhiteBalanceRequest: Codable, Hashable, Sendable {
    case auto
    case lockCurrent
    case manual(kelvin: Double, tint: Double)
}

public struct CameraReadout: Codable, Hashable, Sendable {
    public var aperture: Double
    public var shutterSeconds: Double
    public var iso: Double
    public var lensPosition: Double
    public var kelvin: Double
    public var tint: Double
    public var meterOffsetEV: Double
    public var isFocusing: Bool
    public init(aperture: Double, shutterSeconds: Double, iso: Double, lensPosition: Double,
                kelvin: Double, tint: Double, meterOffsetEV: Double, isFocusing: Bool) {
        self.aperture = aperture
        self.shutterSeconds = shutterSeconds
        self.iso = iso
        self.lensPosition = lensPosition
        self.kelvin = kelvin
        self.tint = tint
        self.meterOffsetEV = meterOffsetEV
        self.isFocusing = isFocusing
    }
}

public struct LensCapabilities: Codable, Hashable, Sendable {
    public var lens: Lens
    public var apertureStops: [Double]            // one item = fixed iris
    public var apertureRange: ClosedRange<Double>
    public var isoRange: ClosedRange<Double>
    public var shutterRange: ClosedRange<Double>  // seconds
    public var maxZoomBeforeUpscale: Double
    public var supportsManualFocus: Bool
    public var videoModes: [VideoMode]
    public var photoModes: [PhotoMode]
    public var driveModes: [VideoMode]            // above 30 frames a second, only for a drive
    public init(lens: Lens, apertureStops: [Double], apertureRange: ClosedRange<Double>,
                isoRange: ClosedRange<Double>, shutterRange: ClosedRange<Double>,
                maxZoomBeforeUpscale: Double, supportsManualFocus: Bool,
                videoModes: [VideoMode], photoModes: [PhotoMode], driveModes: [VideoMode] = []) {
        self.lens = lens
        self.apertureStops = apertureStops
        self.apertureRange = apertureRange
        self.isoRange = isoRange
        self.shutterRange = shutterRange
        self.maxZoomBeforeUpscale = maxZoomBeforeUpscale
        self.supportsManualFocus = supportsManualFocus
        self.videoModes = videoModes
        self.photoModes = photoModes
        self.driveModes = driveModes
    }
}

public enum ThermalLevel: String, Codable, Sendable {
    case nominal, fair, serious, critical, shutdown
}
