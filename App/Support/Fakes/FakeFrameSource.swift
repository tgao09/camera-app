import AVFoundation
import CamCore
import CoreVideo
import Foundation

/// Draws 24 frames a second and hands them out on its own media queue, as the real camera does.
/// `@unchecked Sendable`: every variable is only touched on `queue`.
final class FakeFrameSource: @unchecked Sendable {
    static let framesPerSecond: Int32 = 24

    private let queue = DispatchQueue(label: "procam.fake.media", qos: .userInteractive)
    private var timer: (any DispatchSourceTimer)?
    private var consumers: [any FrameConsumer] = []
    private var recorder: (any FrameConsumer)?
    private var kind: FrameKind? = .log2YCbCr
    private var lens = Lens.wide24
    private var readout: CameraReadout
    private var frame = 0
    private var startTime = CMTime.zero
    private var pool: CVPixelBufferPool?
    private var painted: (pattern: FakePattern, luma: [[UInt16]], chroma: [[UInt16]])?

    init(readout: CameraReadout) { self.readout = readout }

    func setConsumers(_ consumers: [any FrameConsumer]) { queue.async { self.consumers = consumers } }
    /// Waits, so that no frame reaches a recorder after it was taken away.
    func setRecorder(_ recorder: (any FrameConsumer)?) { queue.sync { self.recorder = recorder } }
    /// `kind` nil: this layout delivers no frames.
    func setKind(_ kind: FrameKind?) { queue.async { self.kind = kind } }
    func set(readout: CameraReadout, lens: Lens) {
        queue.async {
            self.readout = readout
            self.lens = lens
        }
    }

    func start() {
        queue.async { [weak self] in
            guard let self, self.timer == nil else { return }
            self.startTime = CMTimeSubtract(CMClockGetTime(CMClockGetHostTimeClock()),
                                            CMTime(value: CMTimeValue(self.frame), timescale: Self.framesPerSecond))
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: 1.0 / Double(Self.framesPerSecond), leeway: .milliseconds(1))
            timer.setEventHandler { [weak self] in self?.deliver() }
            timer.resume()
            self.timer = timer
        }
    }

    func stop() {
        queue.async {
            self.timer?.cancel()
            self.timer = nil
        }
    }

    private func deliver() {
        guard let kind, let next = makeFrame(kind: kind) else { return }
        frame += 1
        recorder?.consume(next)
        for consumer in consumers { consumer.consume(next) }
    }

    /// The newest frame as a picture of its own, for a fake photo.
    func currentFrame() -> CameraFrame? { queue.sync { makeFrame(kind: .photoPreview) } }

    private func makeFrame(kind: FrameKind) -> CameraFrame? {
        guard let buffer = makePixelBuffer() else { return nil }
        let time = CMTimeAdd(startTime, CMTime(value: CMTimeValue(frame), timescale: Self.framesPerSecond))
        var description: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                     formatDescriptionOut: &description)
        guard let description else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: Self.framesPerSecond),
                                        presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                 formatDescription: description, sampleTiming: &timing,
                                                 sampleBufferOut: &sample)
        guard let sample else { return nil }
        let info = FrameInfo(ptsSeconds: time.seconds, lens: lens, iso: readout.iso,
                             shutterSeconds: readout.shutterSeconds, aperture: readout.aperture, infoIsFromFrame: true)
        return CameraFrame(sampleBuffer: sample, pixelBuffer: buffer, kind: kind, colour: .appleLog2, info: info)
    }

    private func makePixelBuffer() -> CVPixelBuffer? {
        if pool == nil {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                kCVPixelBufferWidthKey: FakePattern.width,
                kCVPixelBufferHeightKey: FakePattern.height,
                kCVPixelBufferMetalCompatibilityKey: true,
                kCVPixelBufferIOSurfacePropertiesKey: [String: String](),
            ]
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
        }
        var made: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &made) == kCVReturnSuccess,
              let buffer = made else { return nil }
        paint(buffer)
        CVBufferSetAttachment(buffer, kCVImageBufferLogTransferFunctionKey,
                              kCVImageBufferLogTransferFunction_AppleLog2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey,
                              kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
        return buffer
    }

    /// Only three kinds of row exist, so they are worked out once and copied into every frame.
    private func paint(_ buffer: CVPixelBuffer) {
        let pattern = FakePattern(iso: readout.iso, calibration: .builtIn(lens))
        if painted?.pattern != pattern {
            let samples = [FakePattern.ramp.y, FakePattern.red.y, FakePattern.height - 2]
            painted = (pattern, samples.map(pattern.lumaRow), samples.map(pattern.chromaRow))
        }
        guard let painted, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return }
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)

        func rowKind(_ y: Int) -> Int {
            if y < FakePattern.ramp.height { return 0 }
            return y >= FakePattern.red.y && y < FakePattern.red.y + FakePattern.red.height ? 1 : 2
        }
        func copy(_ row: [UInt16], to address: UnsafeMutableRawPointer) {
            row.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress { memcpy(address, base, bytes.count) }
            }
        }
        for y in 0..<FakePattern.height { copy(painted.luma[rowKind(y)], to: luma + y * lumaStride) }
        for y in 0..<FakePattern.height / 2 { copy(painted.chroma[rowKind(y * 2)], to: chroma + y * chromaStride) }

        for index in 0..<FakePattern.counterBits {
            let square = FakePattern.counterSquare(index)
            let row = [UInt16](repeating: FakePattern.counterPixel(index, frame: frame).y << 6, count: square.width)
            for y in square.y..<square.y + square.height { copy(row, to: luma + y * lumaStride + square.x * 2) }
        }
    }
}
