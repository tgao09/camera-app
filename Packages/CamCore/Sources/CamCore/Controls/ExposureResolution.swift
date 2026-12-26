import Foundation

public enum ExposureControl: String, Codable, CaseIterable, Sendable { case iris, shutter, iso }

/// What the camera will be asked to do, and what had to change to get there.
public struct ExposureResolution: Codable, Hashable, Sendable {
    public var request: ExposureRequest
    public var madeManual: [ExposureControl]
    public var madeAuto: [ExposureControl]
    /// True when the camera accepted nothing. `request` is then the last one that worked.
    public var wasRefused: Bool
    public init(request: ExposureRequest, madeManual: [ExposureControl] = [],
                madeAuto: [ExposureControl] = [], wasRefused: Bool = false) {
        self.request = request
        self.madeManual = madeManual
        self.madeAuto = madeAuto
        self.wasRefused = wasRefused
    }
}

/// Not every mix of auto and manual is accepted, and one iPhone 18 Pro app reports that all three manual
/// was refused too. This tries the wanted mix first, then makes ISO, shutter and iris manual one after the
/// other at their current values, and as the last step gives the iris back to the camera.
/// `supports` is asked at most 5 times. All three on auto needs no question: that is continuous auto exposure.
public func resolveExposure(_ wanted: ExposureRequest, readout: CameraReadout, lastAccepted: ExposureRequest,
                            supports: (ExposureRequest) -> Bool) -> ExposureResolution {
    func isAuto(_ request: ExposureRequest, _ control: ExposureControl) -> Bool {
        switch control {
        case .iris: request.aperture == .auto
        case .shutter: request.shutterSeconds == .auto
        case .iso: request.iso == .auto
        }
    }
    if ExposureControl.allCases.allSatisfy({ isAuto(wanted, $0) }) { return ExposureResolution(request: wanted) }

    var candidates = [wanted]
    var next = wanted
    if next.iso == .auto { next.iso = .manual(readout.iso); candidates.append(next) }
    if next.shutterSeconds == .auto { next.shutterSeconds = .manual(readout.shutterSeconds); candidates.append(next) }
    if next.aperture == .auto { next.aperture = .manual(readout.aperture); candidates.append(next) }
    next.aperture = .auto
    if !candidates.contains(next) { candidates.append(next) }

    for candidate in candidates where supports(candidate) {
        return ExposureResolution(
            request: candidate,
            madeManual: ExposureControl.allCases.filter { isAuto(wanted, $0) && !isAuto(candidate, $0) },
            madeAuto: ExposureControl.allCases.filter { !isAuto(wanted, $0) && isAuto(candidate, $0) })
    }
    return ExposureResolution(request: lastAccepted, wasRefused: true)
}
