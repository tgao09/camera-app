import CamCore
import Foundation
import Synchronization

/// What a running check works with: the camera, the screen's text and questions, and the list of findings.
///
/// Skip cancels the check's task, but the camera must never be left halfway through a change. So every call to it runs
/// in a task of its own, which a cancelled check still waits for.
@MainActor final class BenchContext {
    let id: Int
    let model: AppModel
    private let runner: BenchRunner
    private(set) var values: [String: BenchValue] = [:]
    private(set) var problems: [String] = []
    private(set) var answers: [String] = []
    /// The check worked, but nobody can say whether its result is right.
    var isUnsure = false

    init(check id: Int, model: AppModel, runner: BenchRunner) {
        self.id = id
        self.model = model
        self.runner = runner
    }

    var tools: BenchTools { runner.tools }
    var snapshot: CameraSnapshot { model.camera.snapshot }
    var keepsClips: Bool { runner.file.keepsClips }
    var hasLeftApp: Bool { runner.hasLeftApp }
    var isInFront: Bool { runner.isInFront }
    func bestLayout(for mode: VideoMode) -> CaptureLayout { runner.bestLayout(for: mode) }
    func noteUnfinishedTake(_ files: [URL]?) async { await runner.noteUnfinishedTake(files) }
    func rememberView() async { await runner.rememberView(of: model) }
    func putBackView() { runner.putBackView(on: model) }

    // MARK: Findings

    func note(_ name: String, _ value: Double) { values[name] = BenchValue(value) }
    func note(_ name: String, _ value: Int) { values[name] = .number(Double(value)) }
    func note(_ name: String, _ value: String) { values[name] = .text(value) }
    func note(_ name: String, _ value: Bool) { values[name] = .text(value ? "yes" : "no") }
    func problem(_ text: String) { problems.append(text) }
    func keep(_ take: BenchTake, trial: LayoutTrial?) { runner.note(take, trial: trial) }
    func keep(_ trial: LayoutTrial) { runner.note(trial) }

    /// A piece of a check that the others don't depend on. Its failure is noted, and the check goes on.
    /// Returns the reason when it had to be left out, which is no failure.
    @discardableResult
    func part(_ name: String, _ body: () async throws -> Void) async throws -> BenchSkip? {
        do {
            try await body()
        } catch let skip as BenchSkip {
            note("\(name).skipped", skip.localizedDescription)
            return skip
        } catch let error where !(error is CancellationError) {
            note("\(name).error", "\(error)")
            problem("\(name): \(error.localizedDescription)")
        }
        return nil
    }

    // MARK: The person

    func say(_ text: String) { runner.say(text) }

    func ask(_ text: String, _ options: [String]) async throws -> String {
        let answer = try await runner.ask(text, options)
        answers.append("\(text) \(answer).")
        return answer
    }

    // MARK: Time

    /// Counts down on the screen, and ends early when `isOver`. `each` runs about once a second.
    func wait(_ seconds: Double, _ text: String, each: () -> Void = {}, until isOver: () -> Bool = { false }) async throws {
        let end = ContinuousClock.now + .seconds(seconds * tools.pace)
        while !isOver() {
            let left = ContinuousClock.now.duration(to: end) / .seconds(1)
            guard left > 0 else { break }
            say("\(text) \(Self.time(left)) left.")
            // Checked more often than shown, so that a take that broke ends the wait at once.
            let next = ContinuousClock.now + .seconds(min(left, 1))
            while ContinuousClock.now < next, !isOver() {
                try await Task.sleep(until: min(next, .now + .milliseconds(100)), clock: .continuous)
            }
            each()
        }
    }

    private static func time(_ seconds: Double) -> String {
        let seconds = Int(seconds.rounded(.up))
        if seconds == 1 { return "1 second" }
        return seconds < 90 ? "\(seconds) seconds" : "\(seconds / 60):\(String(format: "%02d", seconds % 60)) minutes"
    }

    /// False when it didn't happen in time.
    func eventually(_ seconds: Double, _ condition: () -> Bool) async throws -> Bool {
        let end = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            guard ContinuousClock.now < end else { return false }
            try await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    /// Runs a piece of work that may never come back. False when it took too long. It then goes on by itself.
    func finishes(within seconds: Double, _ work: @escaping @Sendable () async -> Void) async throws -> Bool {
        let flag = Flag()
        Task {
            await work()
            flag.set()
        }
        return try await eventually(seconds) { flag.isSet }
    }

    private final class Flag: Sendable {
        private let value = Mutex(false)
        var isSet: Bool { value.withLock { $0 } }
        func set() { value.withLock { $0 = true } }
    }

    // MARK: The camera

    func camera<Result: Sendable>(_ call: @escaping @Sendable (any CameraControlling) async throws -> Result) async throws -> Result {
        let camera = model.environment.camera
        return try await Task { try await call(camera) }.value
    }

    /// The snapshot as the camera has it now. The one in the model can lag a little.
    func newest() async -> CameraSnapshot {
        let camera = model.environment.camera
        return await Task {
            for await snapshot in await camera.snapshots() { return snapshot }
            return CameraSnapshot()
        }.value
    }

    /// Puts the camera into a mode and waits until it runs. `layout` nil = the best one known.
    /// A layout that doesn't start is noted as broken.
    func setUp(_ mode: CaptureMode, layout: CaptureLayout? = nil, stop: FocalStop = .mm24) async throws {
        guard try await eventually(10, { snapshot.phase == .running }) else { throw BenchProblem("The camera isn’t running.") }
        // Every check measures what the sensor saw. `restore` turns it on again.
        try await camera { try await $0.set(steadiness: .off) }
        do {
            try await camera { try await $0.apply(mode, layout: layout) }
        } catch {
            if let layout, let video = mode.video, CameraError.isLayoutFault(error) {
                keep(LayoutTrial(check: id, mode: video, layout: layout.rawValue, outcome: .broken))
            }
            throw error
        }
        if await newest().stop != stop { try await camera { try await $0.select(stop) } }
        try Task.checkCancellation()
        let now = await newest()
        guard now.phase == .running, now.mode == mode, layout == nil || now.layout == layout else {
            throw BenchProblem("The camera didn’t change to this mode.")
        }
        guard try await eventually(5, { snapshot.mode == mode && snapshot.phase == .running && snapshot.stop == stop }) else {
            throw BenchProblem("The camera didn’t change to this mode.")
        }
    }

    /// After every check: everything on auto, and the mode that heats the phone least while the person reads.
    func tidy() async {
        model.camera.setExposure(ExposureRequest())
        model.camera.setFocus(.continuous)
        model.camera.setWhiteBalance(.auto)
        await attempt("mode") { try await $0.apply(.video(FormatChoice.standardMode(.log2)), layout: nil) }
        await attempt("lens") { try await $0.select(.mm24) }
    }

    /// After the test. A white balance held "as it is" is long gone, so it goes back as a number.
    func restore(_ before: CameraSnapshot, setsUpAgain: Bool) async {
        await attempt("stabilization") { try await $0.set(steadiness: before.steadiness) }
        if setsUpAgain { await attempt("new setup") { try await $0.apply(.photo(.proRAW48), layout: nil) } }
        if before.stop.lens != .wide24 { await attempt("lens") { try await $0.select(before.stop.lens.baseStop) } }
        if var mode = before.mode {
            // The test may have hidden our own Log, and then the camera would stay in the mode above.
            if let video = mode.video, !model.settings.values.ownLogOffer.allows(video, lens: before.stop.lens) {
                mode = .video(FormatChoice.standardMode(.log2, rate: video.rate, codec: video.codec))
            }
            await attempt("mode") { [mode] in try await $0.apply(mode, layout: nil) }
        }
        await attempt("focal length") { try await $0.select(before.stop) }
        model.camera.setExposure(before.exposureChange == nil ? before.requestedExposure : before.exposure)
        model.camera.setFocus(before.focus)
        if before.whiteBalance == .lockCurrent, let readout = before.readout {
            model.camera.setWhiteBalance(.manual(kelvin: readout.kelvin, tint: readout.tint))
        } else {
            model.camera.setWhiteBalance(before.whiteBalance)
        }
        // Kept clips show up in the library.
        await model.takes.reload()
    }

    private func attempt(_ step: String, _ call: @escaping @Sendable (any CameraControlling) async throws -> Void) async {
        do { try await camera(call) } catch {
            Log.error(.bench, "camera not put back", ["step": step, "error": "\(error)"])
        }
    }

    /// Looks at every frame while `body` runs.
    func watching<Result>(_ body: (BenchFrames) async throws -> Result) async throws -> Result {
        let frames = BenchFrames()
        model.addFrameConsumer(frames)
        defer { model.removeFrameConsumer(frames) }
        return try await body(frames)
    }
}
