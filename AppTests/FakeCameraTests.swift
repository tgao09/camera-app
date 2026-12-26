import CamCore
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import ProCam

private func middle(_ rect: PixelRect) -> (x: Int, y: Int) { (rect.x + rect.width / 2, rect.y + rect.height / 2) }

private func latest(_ camera: FakeCamera) async throws -> CameraSnapshot {
    var values = await camera.snapshots().makeAsyncIterator()
    let snapshot = await values.next()
    return try #require(snapshot)
}

private func frameNumber(_ frame: CameraFrame) throws -> Int {
    try (0..<FakePattern.counterBits).reduce(0) { number, index in
        let place = middle(FakePattern.counterSquare(index))
        let luma = try pixel(of: frame.pixelBuffer, x: place.x, y: place.y).y
        return number * 2 + (luma > 500 ? 1 : 0)
    }
}

@Test func tenFramesCarryTheCounterAndTheClipPatch() async throws {
    let camera = FakeCamera()
    let collector = FrameCollector(limit: 10)
    await camera.set(exposure: ExposureRequest(iso: .manual(800)))
    await camera.setConsumers([collector])
    await camera.start()
    let frames = try await within { try await collector.frames() }
    await camera.stop()

    let first = try frameNumber(frames[0])
    for (index, frame) in frames.enumerated() {
        let number = try frameNumber(frame)
        #expect(number == first + index)
        #expect(frame.info.iso == 800)
        #expect(frame.kind == .log2YCbCr)
    }
    let gap = frames[1].sampleBuffer.presentationTimeStamp - frames[0].sampleBuffer.presentationTimeStamp
    #expect(abs(gap.seconds - 1.0 / 24) < 0.0001)

    let clipCode = LensCalibration.builtIn(.wide24).green.code(iso: 800)
    let clip = middle(FakePattern.clip), grey = middle(FakePattern.grey), red = middle(FakePattern.red)
    let buffer = frames[0].pixelBuffer
    let clipPixel = try pixel(of: buffer, x: clip.x, y: clip.y)
    let greyPixel = try pixel(of: buffer, x: grey.x, y: grey.y)
    let redPixel = try pixel(of: buffer, x: red.x, y: red.y)
    let rampStart = try pixel(of: buffer, x: 0, y: 0)
    let rampEnd = try pixel(of: buffer, x: FakePattern.width - 1, y: 0)
    #expect(Int(clipPixel.y) == AppleLog.lumaCode10(clipCode))
    #expect(greyPixel.y == 492)
    #expect(redPixel == FakePattern.redPixel)
    #expect(rampStart.y == 64)
    #expect(rampEnd.y == 940)
}

@Test func framesAreTaggedAsAppleLog2() async throws {
    let camera = FakeCamera()
    let collector = FrameCollector(limit: 1)
    await camera.setConsumers([collector])
    await camera.start()
    let frames = try await within { try await collector.frames() }
    let frame = try #require(frames.first)
    await camera.stop()
    let transfer = CVBufferCopyAttachment(frame.pixelBuffer, kCVImageBufferLogTransferFunctionKey, nil) as? String
    #expect(transfer == kCVImageBufferLogTransferFunction_AppleLog2 as String)
    let format = try #require(frame.sampleBuffer.formatDescription)
    #expect(format.mediaSubType.rawValue == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
}

@Test func exposureIsClampedAndReadBack() async throws {
    let camera = FakeCamera()
    await camera.set(exposure: ExposureRequest(aperture: .manual(1), shutterSeconds: .manual(1), iso: .manual(99_999)))
    let snapshot = try await latest(camera)
    #expect(snapshot.readout?.aperture == 1.48)
    #expect(snapshot.readout?.shutterSeconds == 1.0 / 24)
    #expect(snapshot.readout?.iso == 5280)
    #expect(snapshot.exposureChange == nil)
}

@Test func refusedExposureMixIsReported() async throws {
    let camera = FakeCamera(supportsExposure: { !$0.isFullyManual })
    await camera.set(exposure: ExposureRequest(aperture: .manual(2.8), shutterSeconds: .manual(0.01), iso: .manual(200)))
    let snapshot = try await latest(camera)
    #expect(snapshot.exposure.aperture == .auto)
    #expect(snapshot.exposureChange?.madeAuto == [.iris])
}

@Test func openGateRefusesCropStops() async throws {
    let camera = FakeCamera()
    try await camera.select(.mm48)
    try await camera.apply(.video(VideoMode(source: .rawOpenGate, width: 4224, height: 3024, rate: .fps24,
                                            codec: .proResRAW)), layout: nil)
    let snapshot = try await latest(camera)
    #expect(snapshot.stop == .mm24)
    #expect(snapshot.layout == .rawDual)
    await #expect(throws: FakeCameraError.self) { try await camera.select(.mm200) }
}

@Test func takeCountsFramesAndUsesStorage() async throws {
    let storage = FakeProStorage()
    let camera = FakeCamera(recorderFactory: { _, _ in FakeRecorder(storage: storage) })
    let collector = FrameCollector(limit: 12)
    await camera.start()
    let plan = TakePlan(mode: FakeCamera.log2Mode, stop: .mm24, fileName: "A001_1530_24mm_LOG2.mov",
                        usesProStorage: true, recordsAudio: false)
    try await camera.startRecording(plan, to: URL(filePath: "/dev/null"))
    await camera.setConsumers([collector])
    _ = try await within { try await collector.frames() }
    await #expect(throws: FakeCameraError.self) { try await camera.select(.mm13) }
    let result = try await camera.stopRecording(reason: "user")
    await camera.stop()

    #expect(result.videoFrames >= 12)
    #expect(result.endReason == "user")
    #expect(result.firstFrame?.lens == .wide24)
    #expect(storage.state.remainingBytes < FakeProStorage.fullBytes)
    await storage.replenish()
    #expect(storage.state == ProStorageState(status: .ready, initialBytes: FakeProStorage.fullBytes,
                                             remainingBytes: FakeProStorage.fullBytes))
}
