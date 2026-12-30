import CamCore
import CoreVideo
import Foundation
import Synchronization

enum CalibrationError: LocalizedError, Equatable {
    case cameraNotRunning, cameraStopped, noLiveFrames, noFrames, exposureRefused, tooFewPoints, takeRunning, alreadyRunning

    var errorDescription: String? {
        switch self {
        case .cameraNotRunning: "The camera isn’t running."
        case .cameraStopped: "The camera stopped, so the measurement ended early."
        case .noLiveFrames: "This way of recording has no live frames, so the clip point can’t be measured."
        case .noFrames: "The camera sent no usable frames."
        case .exposureRefused: "The camera didn’t accept shutter and ISO by hand."
        case .tooFewPoints: "Too few steps found the clip point, so the old values stay. Use a brighter lamp and hold the phone still."
        case .takeRunning: "The clip point can’t be measured during a take."
        case .alreadyRunning: "The clip point is being measured already."
        }
    }
}

/// Measures where the picture of one lens clips, following the steps of *Calibration* in the spec's colour tab.
/// Make a new one for every run, and add it as a frame consumer before `run`.
///
/// The steps run on the main actor and only ask for frames. Counting pixels happens on the media queue in `consume`.
final class Calibrator: FrameConsumer {
    struct Status: Sendable, Equatable {
        enum Step: Sendable, Equatable { case starting, aiming, tooDark, measuring, lostLamp, checkingRAW, restoring }
        var step = Step.starting
        var share = 0.0             // of the target that is flat at the top, 0...1
        var isFound = false         // the plateau is a real clip point
        var progress = 0.0          // 0...1, from the first ISO step on
    }

    /// Frames that one measurement waits for.
    private struct Job {
        let id: Int
        var kind: FrameKind
        /// What the frames must have been taken with. Values on auto don't matter.
        var exposure: ExposureRequest
        var settledPTS: Double?
        var isSettled: Bool
        var skip: Int
        var wanted: Int
        var counted = 0
        var histogram = ClipHistogram()
        var info: FrameInfo?
        var whiteShares: [Double] = []
    }

    private struct State {
        var snapshot: CameraSnapshot?
        var job: Job?
        var slowest = Duration.zero
    }

    static let shutter = 1.0 / 48, longShutter = 1.0 / 24
    /// The flat top must fill this much of the target before the run starts. A point needs 0.2.
    static let wantedShare = 0.3

    let statuses = Broadcaster(Status())
    private let camera: any CameraControlling
    private let lens: Lens
    private let state = Mutex(State())

    @MainActor private var measurement: ClipMeasurement
    @MainActor private var lastRequest: ExposureRequest?
    @MainActor private var jobs = 0
    @MainActor private var kelvin = ClipMeasurement.kelvin
    /// After a run: the camera refused to go back to the mode or lens from before.
    @MainActor private(set) var isCameraChanged = false

    @MainActor init(camera: any CameraControlling, lens: Lens) {
        self.camera = camera
        self.lens = lens
        measurement = ClipMeasurement(lens: lens)
    }

    // MARK: The run

    /// Ends with a result, an error or a cancelled task. In every case the camera is back as it was.
    @MainActor func run() async throws -> CalibrationRecord {
        let snapshots = await camera.snapshots()
        let follower = Task { for await snapshot in snapshots { self.state.withLock { $0.snapshot = snapshot } } }
        defer { follower.cancel() }
        try await wait(seconds: 2) { $0 != nil }
        guard let before = snapshot, before.phase == .running else { throw CalibrationError.cameraNotRunning }
        guard before.recording == .idle else { throw CalibrationError.takeRunning }
        Log.info(.calibration, "calibration started", ["lens": lens.rawValue])
        do {
            let record = try await measure()
            await restore(before)
            log(record)
            return record
        } catch {
            await restore(before)
            Log.warning(.calibration, "calibration ended early", ["lens": lens.rawValue, "error": "\(error)",
                                                                  "points": measurement.points.count])
            throw error
        }
    }

    @MainActor private func measure() async throws -> CalibrationRecord {
        // Steps 1 and 2: mode, focus, white balance and the widest iris.
        try await camera.set(steadiness: .off)
        try await camera.apply(.video(FormatChoice.standardMode(.log2)), layout: nil)
        try await camera.select(lens.baseStop)
        try await wait(seconds: 3) { $0?.stop.lens == self.lens && $0?.capabilities?.lens == self.lens && $0?.phase == .running }
        guard let now = snapshot, let capabilities = now.capabilities, now.phase == .running else {
            throw CalibrationError.cameraStopped
        }
        guard now.layout != .movieFile else { throw CalibrationError.noLiveFrames }
        if capabilities.supportsManualFocus { await camera.set(focus: .manual(0)) }
        try await setWhiteBalance(ClipMeasurement.kelvin)
        let widest = capabilities.apertureRange.lowerBound
        let steps = ClipMeasurement.isoSteps.filter { capabilities.isoRange.contains($0) }
        guard steps.count >= 4 else { throw CalibrationError.tooFewPoints }

        try await aim(steps: steps, aperture: widest)

        let variantISOs = ClipMeasurement.variantISOs.filter(steps.contains)
        let total = Double(steps.count + 3 * variantISOs.count + 1)
        var done = 0.0
        func advance() {
            done += 1
            publish { $0.progress = done / total }
        }

        // Steps 3 to 6.
        publish { $0.step = .measuring }
        for iso in steps {
            measurement.points.append(try await point(iso: iso, aperture: widest))
            advance()
        }

        // Step 8: the same again with one thing changed.
        let narrow = min(4, capabilities.apertureRange.upperBound)
        if !measurement.irisWasAutomatic, narrow > widest * 1.2 {
            // The blades snap from one end to the other here, which can be heard and felt. So the shutter, which has no
            // moving parts, first takes away as much light as the narrow iris and the proof with half the light would.
            var bright: [Double] = []
            for iso in variantISOs {
                let dim = try await reading(iso: iso, shutter: Self.shutter / 2 * pow(widest / narrow, 2), aperture: widest)
                if measurement.reference(iso: iso)?.stillHolds(in: dim) == true { bright.append(iso) }
            }
            for iso in variantISOs {
                let point = bright.contains(iso) ? try await point(iso: iso, aperture: narrow)
                    : ClipPoint(leftOutAtISO: iso, shutterSeconds: Self.shutter, aperture: narrow, kelvin: kelvin)
                measurement.variants.append(ClipVariant(.iris, point))
                advance()
            }
        } else {
            for _ in variantISOs { advance() }
        }
        for iso in variantISOs {
            let point = try await brighterPoint(iso: iso, shutter: Self.longShutter, aperture: widest)
            measurement.variants.append(ClipVariant(.shutter, point))
            advance()
        }
        try await setWhiteBalance(ClipMeasurement.otherKelvin)
        for iso in variantISOs {
            let point = try await brighterPoint(iso: iso, shutter: Self.shutter, aperture: widest)
            measurement.variants.append(ClipVariant(.whiteBalance, point))
            advance()
        }

        // Step 7 before step 9, because nothing about the RAW frames can save a run with too few points.
        guard let calibration = measurement.calibration(measuredAt: .now) else { throw CalibrationError.tooFewPoints }
        publish { $0.step = .checkingRAW }
        let raw = try await checkRAW(modes: capabilities.videoModes, aperture: widest)
        advance()
        var record = CalibrationRecord(calibration: calibration, iosBuild: DeviceInfo.iosBuild, points: measurement.points,
                                       variants: measurement.variants, rawCheck: raw.text)
        if raw.isBelowWhite {
            record.calibration.notes.append("The sensor itself wasn’t full, so Apple’s Log clips before it does.")
        }
        return record
    }

    /// Runs in a task of its own, because a cancelled one can't wait for the camera.
    @MainActor private func restore(_ before: CameraSnapshot) async {
        publish { $0.step = .restoring }
        state.withLock { $0.job = nil }
        let camera = camera, lens = lens
        isCameraChanged = await Task {
            func attempt(_ step: String, _ call: @Sendable () async throws -> Void) async -> Bool {
                do {
                    try await call()
                    return true
                } catch {
                    Log.error(.calibration, "camera not restored", ["step": step, "error": "\(error)"])
                    return false
                }
            }
            _ = await attempt("stabilization") { try await camera.set(steadiness: before.steadiness) }
            // The old mode may not exist on this lens, and every lens has Log 2. So the lens goes back first.
            if before.stop.lens != lens {
                _ = await attempt("Log 2") { try await camera.apply(.video(FormatChoice.standardMode(.log2)), layout: nil) }
                _ = await attempt("lens") { try await camera.select(before.stop.lens.baseStop) }
            }
            var isBack = true
            if let mode = before.mode { isBack = await attempt("mode") { try await camera.apply(mode, layout: nil) } }
            // Last, because 48 and 200 mm don't exist in open gate.
            isBack = await attempt("focal length") { try await camera.select(before.stop) } && isBack
            // A request that the camera had to change counts as changed, or it would complain a second time.
            await camera.set(exposure: before.exposureChange == nil ? before.requestedExposure : before.exposure)
            await camera.set(focus: before.focus)
            if before.whiteBalance == .lockCurrent, let readout = before.readout {
                await camera.set(whiteBalance: .manual(kelvin: readout.kelvin, tint: readout.tint))
            } else {
                await camera.set(whiteBalance: before.whiteBalance)
            }
            return !isBack
        }.value
    }

    // MARK: Steps

    /// Waits until the person holds the lamp in the target and it surely clips, also with half the light.
    @MainActor private func aim(steps: [Double], aperture: Double) async throws {
        var failures = 0
        while true {
            // The lowest ISO needs the most light. A lamp too weak for it still gives the steps from ISO 200 on.
            let iso = failures < 4 ? steps[0] : steps.first { $0 >= 200 } ?? steps[0]
            let full = try await reading(iso: iso, shutter: Self.shutter, aperture: aperture, frames: 2, skip: 0)
            guard full.isFlatInAllChannels, statuses.value.share >= Self.wantedShare else {
                failures = 0        // a new try, perhaps with another lamp
                publish { $0.step = .aiming }
                continue
            }
            let half = try await reading(iso: iso, shutter: Self.shutter / 2, aperture: aperture, frames: 2, skip: 2)
            if ClipPoint(full, confirmedBy: half).isComplete {
                publish { $0.isFound = true }
                return
            }
            failures += 1
            publish { $0.step = .tooDark }
            // Trying all the time would make the picture flicker.
            let next = ContinuousClock.now + .seconds(1)
            while ContinuousClock.now < next {
                _ = try await reading(iso: iso, shutter: Self.shutter, aperture: aperture, frames: 2, skip: 0)
            }
        }
    }

    /// One ISO step, proven with half the light. Waits a moment when the lamp has slipped out of the target.
    @MainActor private func point(iso: Double, aperture: Double) async throws -> ClipPoint {
        var tries = 0
        while true {
            tries += 1
            let full = try await reading(iso: iso, shutter: Self.shutter, aperture: aperture)
            if !full.isFlatInAllChannels, tries < 3 {
                publish { $0.step = .lostLamp }
                try await Task.sleep(for: .milliseconds(700))
                continue
            }
            let half = try await reading(iso: iso, shutter: Self.shutter / 2, aperture: aperture)
            publish { $0.step = .measuring }
            return ClipPoint(full, confirmedBy: half)
        }
    }

    /// With at least as much light as at the reference point, which was proven, a flat top needs no second proof.
    /// It must not get one either: a camera that clips early at long shutter times would fail it.
    @MainActor private func brighterPoint(iso: Double, shutter: Double, aperture: Double) async throws -> ClipPoint {
        let full = try await reading(iso: iso, shutter: shutter, aperture: aperture)
        if let reference = measurement.reference(iso: iso), reference.isComplete,
           full.light >= 0.99 * reference.shutterSeconds / (reference.aperture * reference.aperture) {
            return ClipPoint(full)
        }
        return ClipPoint(full, confirmedBy: try await reading(iso: iso, shutter: shutter / 2, aperture: aperture))
    }

    /// Step 9. Never fails the run: RAW may not work on this phone at all.
    @MainActor private func checkRAW(modes: [VideoMode], aperture: Double) async throws -> (text: String, isBelowWhite: Bool) {
        guard let mode = modes.first(where: { $0.source == .rawOpenGate && $0.rate == .fps24 }) else {
            return ("Not checked, no RAW mode", false)
        }
        do {
            try await camera.apply(.video(mode), layout: nil)
            try await wait(seconds: 3) { $0?.mode == .video(mode) && $0?.phase == .running }
            guard snapshot?.layout == .rawDual else { return ("Not checked, no RAW frames", false) }
            lastRequest = nil       // the new format starts with new limits
            let job = try await frames(exposure(iso: 100, shutter: Self.shutter, aperture: aperture), kind: .bayer12,
                                       frames: 8, skip: 3)
            guard !job.whiteShares.isEmpty else { return ("Not checked, the RAW frames don’t say their white level", false) }
            let share = job.whiteShares.sorted()[job.whiteShares.count / 2]
            let percent = share.formatted(.percent.precision(.fractionLength(0)))
            return share >= 0.2 ? ("\(percent) of the target at the sensor’s white level", false)
                : ("Only \(percent) of the target at the sensor’s white level", true)
        } catch {
            // Only the person ends the run here. A camera that broke is noticed by `restore`.
            try Task.checkCancellation()
            Log.warning(.calibration, "RAW not checked", ["error": "\(error)"])
            return ("Not checked, RAW didn’t start", false)
        }
    }

    // MARK: Asking the camera

    @MainActor private func exposure(iso: Double, shutter: Double, aperture: Double) -> ExposureRequest {
        ExposureRequest(aperture: measurement.irisWasAutomatic ? .auto : .manual(aperture),
                        shutterSeconds: .manual(shutter), iso: .manual(iso))
    }

    /// Step 4: sets the exposure, waits until it shows in the frames, and counts `frames` of them after `skip`.
    @MainActor private func reading(iso: Double, shutter: Double, aperture: Double, frames count: Int = 8,
                                    skip: Int = 3) async throws -> ClipReading {
        let job = try await frames(exposure(iso: iso, shutter: shutter, aperture: aperture), kind: .log2YCbCr,
                                   frames: count, skip: skip)
        let info = job.info
        // The ISO that the zebras will ask with, which is the one the frames name.
        func known(_ value: Double?, _ wanted: Double) -> Double { value.flatMap { $0 > 0 ? $0 : nil } ?? wanted }
        // The half-light checks would make the number on the screen jump.
        if shutter == Self.shutter { publish { $0.share = job.histogram.shareAtTop } }
        return ClipReading(job.histogram, iso: known(info?.iso, iso), shutterSeconds: known(info?.shutterSeconds, shutter),
                           aperture: known(info?.aperture, aperture), kelvin: kelvin)
    }

    @MainActor private func frames(_ request: ExposureRequest, kind: FrameKind, frames: Int, skip: Int) async throws -> Job {
        let isNew = request != lastRequest
        if isNew {
            await camera.set(exposure: request)
            lastRequest = request
            try await wait(seconds: 3) { $0?.requestedExposure == request }
            try checkCamera()
        }
        guard let accepted = snapshot?.exposure, accepted.iso != .auto, accepted.shutterSeconds != .auto,
              snapshot?.exposureChange?.wasRefused != true else { throw CalibrationError.exposureRefused }
        if request.aperture != .auto, accepted.aperture == .auto { measurement.irisWasAutomatic = true }

        jobs += 1
        state.withLock {
            $0.job = Job(id: jobs, kind: kind, exposure: accepted, isSettled: !isNew, skip: skip, wanted: frames)
        }
        defer { state.withLock { $0.job = nil } }
        let start = ContinuousClock.now
        while true {
            try Task.checkCancellation()
            try checkCamera()
            let waited = ContinuousClock.now - start
            let finished: Job? = state.withLock { state in
                if let snapshot = state.snapshot, snapshot.requestedExposure == request {
                    state.job?.settledPTS = snapshot.exposureSettledPTS
                }
                // iOS doesn't always say when. By then the change is long done.
                if waited > .seconds(1.5) { state.job?.isSettled = true }
                guard let job = state.job, job.counted >= job.wanted else { return nil }
                return job
            }
            if let finished { return finished }
            guard waited < .seconds(5) else { throw CalibrationError.noFrames }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor private func setWhiteBalance(_ kelvin: Double) async throws {
        self.kelvin = kelvin
        await camera.set(whiteBalance: .manual(kelvin: kelvin, tint: 0))
        // Nobody says when it lands. The readout follows, and rounding may keep it a little off.
        let limit = ContinuousClock.now + .seconds(1)
        while ContinuousClock.now < limit, abs((snapshot?.readout?.kelvin ?? 0) - kelvin) > 100 {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: Watching the camera

    private var snapshot: CameraSnapshot? { state.withLock { $0.snapshot } }

    /// Goes on after `seconds` either way. The caller looks at what it needs.
    @MainActor private func wait(seconds: Double, until isDone: (CameraSnapshot?) -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(seconds)
        while !isDone(snapshot), ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// `.starting` passes by when the camera tries another layout.
    private func checkCamera() throws {
        switch snapshot?.phase {
        case .running, .starting: return
        default: throw CalibrationError.cameraStopped
        }
    }

    private func publish(_ change: (inout Status) -> Void) { statuses.update(change) }

    @MainActor private func log(_ record: CalibrationRecord) {
        func text(_ curve: ClipCurve) -> String {
            switch curve {
            case .model(let model, let rms): "\(model.headroomStops) stops, knee ISO \(model.kneeISO), rms \(rms)"
            case .samples(let samples): "\(samples.count) points"
            }
        }
        // Must stay under 2 ms on the phone.
        let slowest = state.withLock { $0.slowest } / .milliseconds(1)
        Log.info(.calibration, "calibration done", [
            "lens": lens.rawValue, "red": text(record.calibration.red), "green": text(record.calibration.green),
            "blue": text(record.calibration.blue), "raw": record.rawCheck ?? "none",
            "notes": record.calibration.notes.joined(separator: " "), "slowestFrameMilliseconds": slowest,
        ])
    }

    // MARK: Media queue

    func consume(_ frame: CameraFrame) {
        guard let id = state.withLock({ Self.admits(frame, to: &$0.job) }) else { return }
        let start = ContinuousClock.now
        var histogram: ClipHistogram?
        var white: Double?
        if frame.kind == .bayer12 {
            white = Self.shareAtWhite(frame.pixelBuffer)
        } else {
            histogram = Self.count(frame.pixelBuffer)
        }
        let time = ContinuousClock.now - start
        state.withLock { state in
            state.slowest = max(state.slowest, time)
            guard var job = state.job, job.id == id else { return }
            state.job = nil         // so that the counts are changed in place and not copied
            if let histogram { job.histogram.merge(histogram) }
            if let white { job.whiteShares.append(white) }
            // A frame in another pixel format isn't counted, and the run ends with `noFrames`.
            if histogram != nil || frame.kind == .bayer12 {
                job.counted += 1
                job.info = frame.info
            }
            state.job = job
        }
    }

    /// The number of the job that wants this frame.
    private static func admits(_ frame: CameraFrame, to job: inout Job?) -> Int? {
        guard var now = job, now.kind == frame.kind, now.counted < now.wanted else { return nil }
        if !now.isSettled {
            let isAfter = now.settledPTS.map { frame.info.ptsSeconds >= $0 } ?? false
            guard isAfter || matches(frame.info, now.exposure) else { return nil }
            now.isSettled = true
        }
        defer { job = now }
        guard now.skip == 0 else {
            now.skip -= 1
            return nil
        }
        return now.id
    }

    /// A frame that names its own exposure proves that the change has arrived. The device's values don't prove it.
    private static func matches(_ info: FrameInfo, _ exposure: ExposureRequest) -> Bool {
        func fits(_ value: Double, _ setting: Setting<Double>) -> Bool {
            setting.manualValue.map { abs(value - $0) <= 0.03 * $0 } ?? true
        }
        return info.infoIsFromFrame && fits(info.iso, exposure.iso) && fits(info.shutterSeconds, exposure.shutterSeconds)
            && fits(info.aperture, exposure.aperture)
    }

    private static func count(_ buffer: CVPixelBuffer) -> ClipHistogram? {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        guard format == kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange || format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
        var histogram = ClipHistogram()
        histogram.add(luma: luma, lumaStride: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0),
                      chroma: chroma, chromaStride: CVPixelBufferGetBytesPerRowOfPlane(buffer, 1),
                      width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                      chromaHeight: CVPixelBufferGetHeightOfPlane(buffer, 1))
        return histogram
    }

    /// Looks at 512 groups of 8 samples in the central quarter. nil when the frame doesn't name its levels.
    private static func shareAtWhite(_ buffer: CVPixelBuffer) -> Double? {
        let values = BayerFrameValues(of: buffer)
        guard let black = values.blackLevel, let white = values.whiteLevel,
              CVPixelBufferGetPixelFormatType(buffer) == BayerDeveloper.rawFormat,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let columns = CVPixelBufferGetWidth(buffer) / 8, rows = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        var groups: [(UInt32, UInt32, UInt32)] = []
        for row in stride(from: rows / 4, to: rows - rows / 4, by: max(1, rows / 2 / 32)) {
            for column in stride(from: columns / 4, to: columns - columns / 4, by: max(1, columns / 2 / 16)) {
                let at = base + row * bytesPerRow + column * 12
                groups.append((at.loadUnaligned(as: UInt32.self), at.loadUnaligned(fromByteOffset: 4, as: UInt32.self),
                               at.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
            }
        }
        return BayerPacking.shareAtWhite(groups, black: black, white: white)
    }
}
