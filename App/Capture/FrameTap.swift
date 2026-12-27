@preconcurrency import AVFoundation
import CamCore
import CoreMedia
import CoreVideo
import Foundation
import Synchronization

/// What all taps of the camera share: who gets the frames, and what is counted.
final class FrameHub: Sendable {
    struct Counts: Sendable, Equatable {
        var frames = 0              // from the output that records
        var dropped = 0
        var frameCarriesExif = false
    }
    private struct State {
        var consumers: [any FrameConsumer] = []
        var recorder: (any TakeRecording)?
        var recordsAudio = false
        /// The part of the clock that belongs to the take. Steadied frames come late, so the first ones after the button
        /// are from before it, and the last ones are still on their way.
        var from: CMTime?
        var until: CMTime?
        var hasPassedEnd = false
        var lens = Lens.wide24
        var readout: CameraReadout?
        var counts = Counts()
    }
    private let state = Mutex(State())

    var counts: Counts { state.withLock { $0.counts } }

    func setConsumers(_ consumers: [any FrameConsumer]) { state.withLock { $0.consumers = consumers } }

    /// `from`: only frames from this moment on. nil = everything that arrives.
    func setRecorder(_ recorder: (any TakeRecording)?, recordsAudio: Bool = false, from: CMTime? = nil) {
        state.withLock {
            $0.recorder = recorder
            $0.recordsAudio = recordsAudio
            $0.from = from
            $0.until = nil
            $0.hasPassedEnd = false
        }
    }

    func beginTake(at time: CMTime) { state.withLock { $0.from = time } }

    /// The recorder gets no frames from after this moment. `hasPassedEnd` says when it has all of them.
    func endTake(at time: CMTime) { state.withLock { $0.until = time } }

    var hasPassedEnd: Bool { state.withLock { $0.hasPassedEnd } }

    /// The device's own values, for frames that don't carry theirs.
    func setReadout(_ readout: CameraReadout?, lens: Lens) {
        state.withLock {
            $0.readout = readout
            $0.lens = lens
        }
    }

    func resetCounts() { state.withLock { $0.counts = Counts() } }

    fileprivate func info(for sampleBuffer: CMSampleBuffer) -> FrameInfo {
        let own = FrameExposure(of: sampleBuffer)
        let (lens, readout) = state.withLock { state in
            if own != nil { state.counts.frameCarriesExif = true }
            return (state.lens, state.readout)
        }
        return FrameInfo(ptsSeconds: sampleBuffer.presentationTimeStamp.seconds, lens: lens,
                         iso: own?.iso ?? readout?.iso ?? 0,
                         shutterSeconds: own?.shutterSeconds ?? readout?.shutterSeconds ?? 0,
                         aperture: own?.aperture ?? readout?.aperture ?? 0, infoIsFromFrame: own != nil)
    }

    /// The recorder comes first, and gets only the frames that belong in the file.
    func deliver(_ frame: CameraFrame, isRecorded: Bool, isShown: Bool) {
        let time = frame.sampleBuffer.presentationTimeStamp
        let (recorder, consumers) = state.withLock { state in
            if isRecorded { state.counts.frames += 1 }
            var recorder = isRecorded ? state.recorder : nil
            if let from = state.from, time < from { recorder = nil }
            if isRecorded, let until = state.until, time >= until {
                state.hasPassedEnd = true
                recorder = nil
            }
            return (recorder, isShown ? state.consumers : [])
        }
        recorder?.consume(frame)
        for consumer in consumers { consumer.consume(frame) }
    }

    fileprivate func deliverAudio(_ sampleBuffer: CMSampleBuffer) {
        state.withLock { $0.recordsAudio ? $0.recorder : nil }?.consumeAudio(sampleBuffer)
    }

    fileprivate func countDrop() -> Int {
        state.withLock {
            $0.counts.dropped += 1
            return $0.counts.dropped
        }
    }
}

/// Receives the frames of one output on the media queue and passes them on.
/// `@unchecked Sendable`: the variables are only touched on the media queue.
final class FrameTap: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let hub: FrameHub
    private let kind: FrameKind
    private let isRecorded: Bool
    private let isShown: Bool
    private var lastFormat: CMFormatDescription?
    private var colour = FrameColour.untagged

    init(hub: FrameHub, kind: FrameKind, isRecorded: Bool, isShown: Bool = true) {
        self.hub = hub
        self.kind = kind
        self.isRecorded = isRecorded
        self.isShown = isShown
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = sampleBuffer.imageBuffer else { return }
        readColour(of: buffer, format: sampleBuffer.formatDescription)
        hub.deliver(CameraFrame(sampleBuffer: sampleBuffer, pixelBuffer: buffer, kind: kind, colour: colour,
                                info: hub.info(for: sampleBuffer)), isRecorded: isRecorded, isShown: isShown)
    }

    func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard isRecorded else { return }
        let count = hub.countDrop()
        // The 1st, 2nd, 4th, 8th ... so that a bad minute doesn't fill the log.
        guard count & (count - 1) == 0 else { return }
        let reason = CMGetAttachment(sampleBuffer, key: kCMSampleBufferAttachmentKey_DroppedFrameReason, attachmentModeOut: nil)
        Log.warning(.camera, "iOS dropped a frame", ["count": count, "reason": reason as? String ?? "unknown"])
    }

    private func readColour(of buffer: CVPixelBuffer, format new: CMFormatDescription?) {
        guard kind != .bayer12, let new else { return }
        if let lastFormat, lastFormat === new || CMFormatDescriptionEqual(lastFormat, otherFormatDescription: new) { return }
        lastFormat = new
        // A Log frame without tags is still a Log frame: the device was set to Apple Log 2.
        colour = FrameColour(tagsOf: buffer, missing: kind == .log2YCbCr ? .appleLog2 : .untagged)
        let details: [String: any Sendable] = [
            "kind": "\(kind)", "width": CVPixelBufferGetWidth(buffer), "height": CVPixelBufferGetHeight(buffer),
            "pixelFormat": FormatCatalog.fourCharacters(CVPixelBufferGetPixelFormatType(buffer)),
            "transfer": colour.transfer.rawValue, "primaries": colour.primaries.rawValue, "matrix": colour.matrix.rawValue,
        ]
        if FrameColour.hasTags(buffer) {
            Log.info(.camera, "first frame of its kind", details)
        } else {
            Log.warning(.camera, "frame without color tags", details)
        }
    }
}

/// Passes sound to the recorder, on the media queue.
final class AudioTap: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, Sendable {
    private let hub: FrameHub

    init(hub: FrameHub) { self.hub = hub }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        hub.deliverAudio(sampleBuffer)
    }
}
