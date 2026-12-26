import AVFoundation
import CamCore
import Foundation

enum CameraError: LocalizedError, Equatable {
    case unsupportedPhone
    case noLens(Lens)
    case noFormat
    case notOffered(FocalStop)
    case hidden
    case takeRunning(String)
    case alreadyRecording
    case noTake
    case notRunning
    case modeChanged
    /// `nearest` is what this lens offers instead.
    case photoNotOffered(PhotoMode, nearest: PhotoMode?)
    case photoNeedsFullPicture
    case photoBusy
    case photoFailed
    case photoLost
    case interrupted
    case tooHot
    case tooHotForBakedLook
    case bakedLookNeedsFrames
    case whiteBalanceNotLocked
    case storage(ProStorageState.Status)
    /// This way of connecting the camera doesn't work here. Another layout may.
    case layout(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedPhone: "No rear camera was found. ProCam is made for the iPhone 18 Pro."
        case .noLens(let lens): "The \(lens.name) camera isn't available."
        case .noFormat: "This lens doesn't offer that mode."
        case .notOffered(let stop): "\(stop.rawValue) mm isn't available in this mode."
        case .hidden: "This mode didn't work on this phone with this version of iOS, so it's hidden."
        case .takeRunning(let what): "The \(what) can't change during a take."
        case .alreadyRecording: "A take is already running."
        case .noTake: "No take is running."
        case .notRunning: "The camera isn't running."
        case .modeChanged: "The camera is in another mode now. Try again."
        case .photoNotOffered(let mode, let nearest?): "This lens doesn't offer \(mode.title). Use \(nearest.title) instead."
        case .photoNotOffered(let mode, nil): "This lens doesn't offer \(mode.title)."
        case .photoNeedsFullPicture: "\(PhotoMode.bayer12.title) works only without zoom, at 13, 24 or 100 mm."
        case .photoBusy: "The camera is still busy with the last photo."
        case .photoFailed: "iOS didn't deliver the photo. Try again."
        case .photoLost: "The camera stopped before the photo was finished."
        case .interrupted: "iOS paused the camera."
        case .tooHot: "The phone is too hot to record. Let it cool down first."
        case .tooHotForBakedLook: "The phone is too hot to record this look into the file. Turn that option off, or let it cool down."
        case .bakedLookNeedsFrames: "A look can't be put into the take in the basic preview. Turn that option off."
        case .whiteBalanceNotLocked: "White balance couldn't be locked, which a RAW take needs."
        case .storage(.notConfigured): "Pro Video Storage isn't set up yet. Reserve space for it in Settings."
        case .storage(.unsupported): "This phone has no Pro Video Storage, which ProRes needs."
        case .storage: "Pro Video Storage can't be used right now."
        case .layout: "The camera didn't accept this way of recording."
        }
    }

    /// True when another layout may help. Heat, a call, a full disk or a missing lens say nothing about the layout,
    /// and must not switch it off until the next iOS update.
    static func isLayoutFault(_ error: any Error) -> Bool {
        if let error = error as? CameraError {
            if case .layout = error { return true }
            return false
        }
        if let error = error as? RecordError {
            switch error {
            case .noSettings, .noMovieOutput, .codecNotOffered, .wrongFrameSize, .noFrames, .endedByItself, .system(nil): return true
            case .system(let cause?): return isLayoutFault(cause)
            default: return false
            }
        }
        if error is CancellationError { return false }
        if let error = error as? AVError {
            let unrelated: Set<AVError.Code> = [.diskFull, .sessionWasInterrupted, .operationInterrupted,
                                                .mediaServicesWereReset, .maximumFileSizeReached,
                                                .deviceInUseByAnotherApplication, .deviceNotConnected, .deviceWasDisconnected,
                                                .deviceLockedForConfigurationByAnotherProcess,
                                                .deviceAlreadyUsedByAnotherSession, .applicationIsNotAuthorizedToUseDevice]
            return !unrelated.contains(error.code)
        }
        return true
    }
}

extension Lens {
    var name: String {
        switch self {
        case .ultraWide13: "13 mm"
        case .wide24: "24 mm"
        case .tele100: "100 mm"
        }
    }

    var baseStop: FocalStop {
        switch self {
        case .ultraWide13: .mm13
        case .wide24: .mm24
        case .tele100: .mm100
        }
    }
}

extension CaptureMode {
    /// Crops are a zoom, and neither the whole sensor nor plain Bayer RAW can be zoomed.
    var allowsCropStops: Bool {
        switch self {
        case .video(let video): video.allowsCropStops
        case .photo(let photo): photo != .bayer12
        }
    }

    var video: VideoMode? {
        if case .video(let video) = self { video } else { nil }
    }

    /// Frame rate of the session. Photo mode previews at 30.
    var rate: FrameRate { video?.rate ?? FrameRate(frames: 30) }
}
