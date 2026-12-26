import CamCore
import CoreMedia
import CoreVideo
import Foundation
import Metal
import UIKit
import os

/// Develops live RAW frames for a while and measures it, for bench check 12.
/// 1. Put the camera into a RAW mode with the `rawDual` layout.
/// 2. Add this as a frame consumer, then call `run`. Remove it afterwards.
/// 3. To record as well, start a recorder for 4:2:2 or 4:2:0 frames yourself and pass it in. The benchmark hands it
///    the developed frames on its own serial queue, and leaves stopping it to you.
/// `@unchecked Sendable`: `admitted` is guarded by `lock`, every other variable is only touched on `queue`.
final class BayerBenchmark: FrameConsumer, @unchecked Sendable {
    private static let mostInFlight = 3        // the same limit as own Log recording

    /// `@unchecked Sendable`: only handed from the GPU's completion to `queue`.
    private struct Developed: @unchecked Sendable {
        let buffer: CVPixelBuffer
        let time: CMTime
        let info: FrameInfo
        let run: Int
    }

    private let developer: BayerDeveloper
    private let codec: VideoCodec
    private let recorder: (any TakeRecording)?
    private let calibration: LensCalibration?
    private let framesPerSecond: Double
    private let queue = DispatchQueue(label: "procam.bayer.benchmark", qos: .userInitiated)

    private let logger = Logger(subsystem: "app.procam.camera", category: "bayer")
    private let lock = NSLock()

    private var admitted = 0               // frames between `consume` and the end of their work
    private var isRunning = false
    private var runNumber = 0              // a frame that comes back late must not count for the next run
    private var onGPU = 0
    private var result = BayerBenchmarkResult()
    private var gpuTimes: [Double] = []
    private var started = ContinuousClock.now
    private var lastArrival = ContinuousClock.now
    private var lastTime: Double?
    private var packing: BayerPacking?
    private var pool: BayerOutputPool?

    /// `codec` picks the output: HEVC gets 4:2:0, ProRes gets 4:2:2. Without a recorder the frames go nowhere.
    init(developer: BayerDeveloper, codec: VideoCodec = .hevc10, recorder: (any TakeRecording)? = nil,
         calibration: LensCalibration? = nil, framesPerSecond: Double = 24) {
        self.developer = developer
        self.codec = codec
        self.recorder = recorder
        self.calibration = calibration
        self.framesPerSecond = framesPerSecond
    }

    func consume(_ frame: CameraFrame) {
        guard frame.kind == .bayer12 else { return }
        // Decided here, so that a slow queue never holds on to the camera's few buffers.
        let isAdmitted = lock.withLock {
            guard admitted < Self.mostInFlight else { return false }
            admitted += 1
            return true
        }
        let time = frame.info.ptsSeconds
        queue.async {
            if isAdmitted { self.develop(frame) } else { self.skip(at: time) }
        }
    }

    /// Frames count from now on.
    func hasBegun() async -> Bool { await onQueue { self.isRunning } }

    func run(seconds: Double) async throws -> BayerBenchmarkResult {
        let batteryBefore = await Self.battery()
        // Compiling shaders takes longer than a frame, and must not look like missed ones.
        try await onQueue { Result { try self.developer.prepare(codec: self.codec) } }.get()
        await onQueue { self.begin() }
        do {
            let end = ContinuousClock.now + .seconds(seconds)
            while ContinuousClock.now < end {
                try await Task.sleep(until: min(end, .now + .seconds(5)), clock: .continuous)
                await onQueue { self.noteHeat() }
            }
        } catch {
            await onQueue { self.isRunning = false }
            throw error
        }
        await onQueue { self.end() }
        // Whatever is still on the GPU counts too, but a hung GPU must not hang the bench.
        let limit = ContinuousClock.now + .seconds(2)
        while await onQueue({ self.onGPU > 0 }), ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(10))
        }
        var result = await onQueue { self.finishedResult() }
        if let batteryBefore, let after = await Self.battery() { result.batteryUsed = max(0, batteryBefore - after) }
        return result
    }

    // MARK: On `queue`

    private func begin() {
        runNumber += 1
        onGPU = 0
        result = BayerBenchmarkResult()
        gpuTimes = []
        lastTime = nil
        packing = nil
        started = .now
        lastArrival = started
        isRunning = true
        noteHeat()
    }

    private func end() {
        isRunning = false
        result.seconds = (ContinuousClock.now - started) / .seconds(1)
        // A camera that stopped sending leaves no gap between two frames.
        let silence = (ContinuousClock.now - lastArrival) / .seconds(1)
        if silence > 0.25 {                    // less is ordinary jitter
            result.missingFromCamera += BayerBenchmarkResult.missing(between: 0, and: silence,
                                                                     framesPerSecond: framesPerSecond)
        }
    }

    private func finishedResult() -> BayerBenchmarkResult {
        result.failed += onGPU                 // never came back
        result.setGPUTimes(gpuTimes)
        result.copiesInput = developer.copiesInput
        return result
    }

    private func noteHeat() {
        let level: ThermalLevel = switch ProcessInfo.processInfo.thermalState {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .critical
        }
        result.heat.append(.init(seconds: (ContinuousClock.now - started) / .seconds(1), level: level))
    }

    private func release() { lock.withLock { admitted -= 1 } }

    private func skip(at time: Double) {
        guard isRunning else { return }
        noteArrival(at: time)
        result.skippedBusy += 1
    }

    private func noteArrival(at time: Double) {
        lastArrival = .now
        if let lastTime {
            result.missingFromCamera += BayerBenchmarkResult.missing(between: lastTime, and: time,
                                                                     framesPerSecond: framesPerSecond)
        } else {
            result.secondsToFirstFrame = (lastArrival - started) / .seconds(1)
        }
        lastTime = time
    }

    private func develop(_ frame: CameraFrame) {
        guard isRunning else { return release() }
        noteArrival(at: frame.info.ptsSeconds)
        do {
            let output = try outputPool(for: frame.pixelBuffer).next()
            guard let commands = GPU.workQueue.makeCommandBuffer() else { throw BayerError.metal("no command buffer") }
            try developer.encode(commandBuffer: commands, raw: frame.pixelBuffer, parameters: parameters(for: frame),
                                 into: output)
            let developed = Developed(buffer: output, time: frame.sampleBuffer.presentationTimeStamp, info: frame.info,
                                      run: runNumber)
            onGPU += 1
            commands.addCompletedHandler { [weak self] done in
                let milliseconds = (done.gpuEndTime - done.gpuStartTime) * 1000
                let error = done.status == .completed ? nil : done.error?.localizedDescription ?? "The GPU gave up."
                guard let self else { return }
                self.queue.async { self.finish(developed, milliseconds: milliseconds, error: error) }
            }
            commands.commit()
        } catch {
            release()
            fail(error.localizedDescription)
        }
    }

    private func parameters(for frame: CameraFrame) -> BayerParameters {
        // A blown or black frame can't tell, so the next one is asked again.
        if self.packing == nil { self.packing = BayerPacking.detect(in: frame.pixelBuffer) }
        let packing = self.packing ?? .littleEndian
        let curve = (calibration ?? .builtIn(frame.info.lens)).green
        let read = BayerFrameValues(of: frame.pixelBuffer)
            .parameters(packing: packing, exposure: curve.linearClip(iso: frame.info.iso))
        result.hasColourValues = read != nil
        var parameters = read ?? .speedTest
        parameters.packing = packing
        return parameters
    }

    private func outputPool(for raw: CVPixelBuffer) throws -> BayerOutputPool {
        let width = CVPixelBufferGetWidth(raw), height = CVPixelBufferGetHeight(raw)
        if let pool, pool.width == width, pool.height == height { return pool }
        let made = try BayerOutputPool(width: width, height: height, codec: codec)
        pool = made
        return made
    }

    private func finish(_ frame: Developed, milliseconds: Double, error: String?) {
        defer { release() }
        guard frame.run == runNumber else { return }
        onGPU -= 1
        if let error { return fail(error) }
        result.developed += 1
        gpuTimes.append(milliseconds)
        guard let recorder else { return }
        guard let sample = sampleBuffer(frame) else { return fail("No sample buffer for a developed frame.") }
        recorder.consume(CameraFrame(sampleBuffer: sample, pixelBuffer: frame.buffer, kind: .log2YCbCr,
                                     colour: .appleLog2, info: frame.info))
    }

    private func fail(_ reason: String) {
        result.failed += 1
        if result.lastError != reason {
            logger.error("RAW benchmark: \(reason, privacy: .public)")
            result.lastError = reason
        }
    }

    private func sampleBuffer(_ frame: Developed) -> CMSampleBuffer? {
        var description: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: frame.buffer,
                                                     formatDescriptionOut: &description)
        guard let description else { return nil }
        var timing = CMSampleTimingInfo(duration: CMTime(seconds: 1 / framesPerSecond, preferredTimescale: 24_000),
                                        presentationTimeStamp: frame.time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: frame.buffer,
                                                 formatDescription: description, sampleTiming: &timing,
                                                 sampleBufferOut: &sample)
        return sample
    }

    // MARK: Helpers

    private func onQueue<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: body()) } }
    }

    @MainActor private static func battery() -> Double? {
        let device = UIDevice.current
        let wasOn = device.isBatteryMonitoringEnabled
        device.isBatteryMonitoringEnabled = true
        defer { device.isBatteryMonitoringEnabled = wasOn }
        return device.batteryLevel < 0 ? nil : Double(device.batteryLevel)
    }
}
