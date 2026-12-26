import CamCore

/// A state of the camera that needs a card in the middle of the screen.
enum CameraNotice: Equatable {
    case noPermission
    case starting
    case interrupted(String)
    case tooHot(isCameraOff: Bool)
    case unsupported(String)
    case failed(String)

    /// nil = the picture is all there is to see.
    init?(_ snapshot: CameraSnapshot) {
        // Heat explains an interruption or a failure better than their own texts do.
        let isTooHot = snapshot.thermal == .critical || snapshot.thermal == .shutdown
        switch snapshot.phase {
        case .needsPermission: self = .noPermission
        case .idle: return nil
        case _ where isTooHot: self = .tooHot(isCameraOff: snapshot.phase != .running || snapshot.thermal == .shutdown)
        case .starting: self = .starting
        case .running: return nil
        case .interrupted(let reason): self = .interrupted(reason)
        // Without a single lens to describe, this phone isn't one the app can use.
        case .failed(let reason): self = snapshot.capabilities == nil ? .unsupported(reason) : .failed(reason)
        }
    }

    var title: String {
        switch self {
        case .noPermission: "ProCam can't see anything yet"
        case .starting: "Starting the camera"
        case .interrupted: "The camera is paused"
        case .tooHot: "The phone is too hot"
        case .unsupported: "This phone can't run ProCam"
        case .failed: "The camera stopped"
        }
    }

    var text: String {
        switch self {
        case .noPermission: "Allow the camera in Settings, then come back."
        case .starting: ""
        case .interrupted(let reason): reason
        case .tooHot(isCameraOff: true): "iOS turned the camera off. Let the phone cool down in the shade."
        case .tooHot(isCameraOff: false): "Recording is off until it has cooled down."
        case .unsupported(let reason), .failed(let reason): reason
        }
    }

    /// Why the record button is off.
    var recordReason: String {
        switch self {
        case .noPermission: "ProCam isn't allowed to use the camera."
        case .starting: "The camera is still starting."
        case .interrupted, .tooHot, .unsupported, .failed: title + "."
        }
    }
}
