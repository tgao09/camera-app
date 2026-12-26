// The delegate follows PhotoProcessor in https://github.com/aar072/lucent, App/Camera/CameraService.swift,
// commit 0a3718f6cb8e8cb90982bea936eff57140cba682, MIT, © Lucent contributors.
// Changed: hands the photo to one waiting caller, can be given up from outside, reads the exposure from the photo's
// own Exif data, and saves the file as the system wrote it.
@preconcurrency import AVFoundation
import CamCore
import Foundation
import ImageIO
import Synchronization

/// Waits for one photo. iOS calls it on a queue of its own, and the camera may give up on it from another,
/// so whichever comes first ends it and the rest is ignored.
final class PhotoProcessor: NSObject, AVCapturePhotoCaptureDelegate, Sendable {
    /// What was true when the shutter was pressed.
    struct Shot: Sendable {
        let mode: PhotoMode
        let stop: FocalStop
        let requested: ExposureRequest
        let readout: CameraReadout?
        let whiteBalance: WhiteBalanceRequest
        let takenAt: Date
    }

    private struct State {
        var photo: CapturedPhoto?
        var error: (any Error)?
        var result: Result<CapturedPhoto, any Error>?
        var caller: CheckedContinuation<CapturedPhoto, any Error>?
    }

    private let shot: Shot
    private let ended: @Sendable () -> Void
    private let state = Mutex(State())

    /// `ended` is called once, when nothing more will come.
    init(_ shot: Shot, ended: @escaping @Sendable () -> Void) {
        self.shot = shot
        self.ended = ended
    }

    /// Call it once.
    func photo() async throws -> CapturedPhoto {
        try await withCheckedThrowingContinuation { caller in
            let result = state.withLock { state in
                if state.result == nil { state.caller = caller }
                return state.result
            }
            if let result { caller.resume(with: result) }
        }
    }

    /// Ends the wait, unless it is over already. A photo that arrived wins over the error.
    func giveUp(_ error: any Error) { end(error) }

    private func end(_ error: (any Error)?) {
        let (caller, result) = state.withLock { state -> (CheckedContinuation<CapturedPhoto, any Error>?, Result<CapturedPhoto, any Error>?) in
            guard state.result == nil else { return (nil, nil) }
            let result: Result<CapturedPhoto, any Error> = if let photo = state.photo {
                .success(photo)
            } else {
                .failure(error ?? state.error ?? CameraError.photoFailed)
            }
            state.result = result
            state.photo = nil
            defer { state.caller = nil }
            return (state.caller, result)
        }
        guard let result else { return }
        if let error { Log.error(.camera, "photo ended with an error", ["error": "\(error)"]) }
        caller?.resume(with: result)
        ended()
    }

    // MARK: From iOS

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: (any Error)?) {
        if let error {
            state.withLock { $0.error = error }
            return
        }
        guard let data = try? ObjC.catching("fileDataRepresentation", { photo.fileDataRepresentation() }) else {
            Log.error(.camera, "photo without a file", ["mode": shot.mode.rawValue])
            return
        }
        let new = captured(photo, data: data)
        state.withLock { $0.photo = new }
    }

    /// Always the last call, also after an error.
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: (any Error)?) {
        end(error)
    }

    private func captured(_ photo: AVCapturePhoto, data: Data) -> CapturedPhoto {
        let own = FrameExposure(exif: photo.metadata[kCGImagePropertyExifDictionary as String] as? [String: Any])
        let readout = shot.readout
        let info = FrameInfo(ptsSeconds: photo.timestamp.seconds, lens: shot.stop.lens, iso: own?.iso ?? readout?.iso ?? 0,
                             shutterSeconds: own?.shutterSeconds ?? readout?.shutterSeconds ?? 0,
                             aperture: own?.aperture ?? readout?.aperture ?? 0, infoIsFromFrame: own != nil)
        // Without Exif data there is nothing to compare, and a false alarm would be worse than none.
        let wasKept = own.map { shot.requested.wasKept(shutterSeconds: $0.shutterSeconds, iso: $0.iso) } ?? true
        let resolved = photo.resolvedSettings
        let size = photo.isRawPhoto ? resolved.rawPhotoDimensions : resolved.photoDimensions
        Log.info(.camera, "photo taken", [
            "mode": shot.mode.rawValue, "stop": shot.stop.rawValue, "width": Int(size.width), "height": Int(size.height),
            "bytes": data.count, "seconds": Date.now.timeIntervalSince(shot.takenAt),
            "shutter": info.shutterSeconds, "iso": info.iso, "exif": own != nil, "exposureKept": wasKept,
        ])
        return CapturedPhoto(fileData: data, mode: shot.mode, info: info, requested: shot.requested,
                             wasExposureChanged: !wasKept, takenAt: shot.takenAt, stop: shot.stop,
                             whiteBalance: .init(request: shot.whiteBalance, kelvin: readout?.kelvin ?? 0,
                                                 tint: readout?.tint ?? 0),
                             width: Int(size.width), height: Int(size.height))
    }
}
