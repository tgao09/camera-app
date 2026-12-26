import Foundation

/// What a tap or a dial move does to a request. Whether the camera accepts it is up to `resolveExposure`.
public enum ExposureLogic {
    public static func setting(_ control: ExposureControl, to value: Setting<Double>,
                               in request: ExposureRequest) -> ExposureRequest {
        var next = request
        switch control {
        case .iris: next.aperture = value
        case .shutter: next.shutterSeconds = value
        case .iso: next.iso = value
        }
        return next
    }

    /// Leaving auto starts from what the camera uses right now, so the picture doesn't jump.
    public static func toggleAuto(_ control: ExposureControl, in request: ExposureRequest,
                                  readout: CameraReadout) -> ExposureRequest {
        let (current, live) = switch control {
        case .iris: (request.aperture, readout.aperture)
        case .shutter: (request.shutterSeconds, readout.shutterSeconds)
        case .iso: (request.iso, readout.iso)
        }
        return setting(control, to: current == .auto ? .manual(live) : .auto, in: request)
    }

    public static func toggleAuto(_ request: FocusRequest, readout: CameraReadout) -> FocusRequest {
        if case .manual = request { .continuous } else { .manual(readout.lensPosition) }
    }

    public static func toggleAuto(_ request: WhiteBalanceRequest, readout: CameraReadout) -> WhiteBalanceRequest {
        request == .auto ? .manual(kelvin: readout.kelvin, tint: readout.tint) : .auto
    }

    /// Keeps the shutter angle, so the time changes. A shutter on auto stays on auto.
    public static func changingFrameRate(_ request: ExposureRequest, from old: FrameRate,
                                         to new: FrameRate) -> ExposureRequest {
        guard let seconds = request.shutterSeconds.manualValue else { return request }
        let angle = Shutter.angle(seconds: seconds, fps: old.value)
        return setting(.shutter, to: .manual(Shutter.seconds(angle: angle, fps: new.value)), in: request)
    }
}
