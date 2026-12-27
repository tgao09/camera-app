import CamCore
import Foundation

/// Why a take couldn't start or broke off. The description is for the screen, `reason` for the take's record.
enum RecordError: LocalizedError {
    case notAvailableYet(String)
    case alreadyUsed
    case noTake
    case fileExists
    case noSettings
    case noMovieOutput
    case codecNotOffered(VideoCodec)
    case storageNotReady(ProStorageState.Status)
    case storageRefused
    case needsProStorage
    case wrongFrameSize(wanted: String, got: String)
    case noFrames
    case badSound
    case tooSlow
    case diskFull
    /// The app can't draw the pictures of this take fast enough. Ends it at once, and the file is kept.
    case cannotKeepUp
    case noLook
    case noColourValues
    case notDeveloped(String)
    case endedByItself
    /// What iOS said. nil = it gave no reason.
    case system((any Error)?)

    var errorDescription: String? {
        switch self {
        case .notAvailableYet(let what): "\(what) isn’t available yet."
        case .alreadyUsed: "This take was already started."
        case .noTake: "No take is running."
        case .fileExists: "There is already a file with this name."
        case .noSettings: "The camera gave no recording settings for this mode."
        case .noMovieOutput: "The camera isn’t ready to record."
        case .codecNotOffered: "The camera doesn’t offer this file format in this mode."
        case .storageNotReady(let status):
            switch status {
            case .unsupported: "This phone has no Pro Video Storage, which ProRes needs."
            case .notConfigured: "ProRes needs Pro Video Storage. Set it up in Settings first."
            case .error: "Pro Video Storage can’t be read."
            case .busy, .ready: "Pro Video Storage is busy. Try again in a moment."
            }
        case .storageRefused: "iOS doesn’t let this app use Pro Video Storage. Record HEVC instead."
        case .needsProStorage: "ProRes can only be recorded to Pro Video Storage or to a drive."
        case .wrongFrameSize: "The camera delivered the wrong picture size, so the take was stopped."
        case .noFrames: "The camera delivered no picture."
        case .badSound: "The sound couldn’t be read."
        case .tooSlow: "The storage was too slow, so the take was stopped."
        case .diskFull: "The phone is almost full, so RAW can’t be recorded."
        case .cannotKeepUp: TakeResult.tooSlowNote
        case .noLook: "Pick a look first, or turn off recording it into the file."
        case .noColourValues: "The RAW frames carry no color values, so the take was stopped."
        case .notDeveloped: "The pictures couldn’t be developed, so the take was stopped."
        case .endedByItself: "iOS ended the recording."
        case .system(let error?): "The recording failed. \(error.localizedDescription)"
        case .system(nil): "The recording failed, and iOS gave no reason."
        }
    }

    var reason: String {
        switch self {
        case .wrongFrameSize: return "wrong frame size"
        case .noFrames: return "no frames"
        case .storageRefused: return "Pro Video Storage refused"
        case .tooSlow: return "writer too slow"
        case .noColourValues: return "no color values in the RAW frames"
        case .notDeveloped(let why): return "frames not developed: \(why)"
        case .endedByItself: return "ended by iOS"
        case .system(let error?):
            if let error = error as? ObjCError { return "\(error.call): \(error.reason)" }
            let error = error as NSError
            return "\(error.domain) \(error.code): \(error.localizedDescription)"
        case .system(nil): return "unknown"
        default: return errorDescription ?? "unknown"
        }
    }

    init(_ error: any Error) { self = error as? RecordError ?? .system(error) }
}
