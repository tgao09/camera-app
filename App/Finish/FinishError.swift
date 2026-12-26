import AVFoundation
import Foundation

/// Why a finished copy couldn't be made. The text goes on the job in the library.
enum FinishError: LocalizedError, Equatable {
    /// ProCam stopped it, because the app was left or the job was removed.
    case cancelled
    /// iOS stopped it. It deserves another try.
    case interrupted
    case rawNotReadable
    case noPicture
    case noName
    case noSpace
    case stuck
    case reading(String)
    case writing(String)
    case metal(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: "The copy was stopped."
        case .interrupted: "iOS interrupted the copy."
        case .rawNotReadable: "This version of iOS can’t read ProRes RAW takes, so they get no finished copy. Use an editor that develops ProRes RAW."
        case .noPicture: "There is no picture in this take."
        case .noName: "The take’s file name has no number, so the copy can’t be named after it."
        case .noSpace: "There isn’t enough free space for this copy."
        case .stuck: "The copy stopped moving."
        case .reading(let reason): "The take can’t be read. \(reason)"
        case .writing(let reason): "The copy can’t be written. \(reason)"
        case .metal(let reason): "The GPU can’t make the copy. \(reason)"
        }
    }

    static func reading(_ error: (any Error)?) -> FinishError {
        wasInterrupted(error) ? .interrupted : .reading(error?.localizedDescription ?? "iOS gave no reason.")
    }
    static func writing(_ error: (any Error)?) -> FinishError {
        wasInterrupted(error) ? .interrupted : .writing(error?.localizedDescription ?? "iOS gave no reason.")
    }

    /// iOS took the decoder or encoder away, for example because the app is being left.
    private static func wasInterrupted(_ error: (any Error)?) -> Bool {
        let code = (error as? AVError)?.code
        return code == .operationInterrupted || code == .mediaServicesWereReset
    }
}
