import CamCore
import Foundation

/// The takes of the bench: made like tony's own, then read back frame by frame, and deleted unless he keeps them.
extension BenchContext {
    /// Reasons for a broken take that say nothing about the layout. The capture engine leaves out the same ones.
    static let unrelated = [RecordError.tooSlow, .storageRefused, .badSound, .diskFull].map { "error: \($0.reason)" }

    /// A take of the camera itself. `body` runs while it records, and the take is stopped whatever happens in it.
    /// `isTry`: there is another way, so the caller decides what a problem means.
    func record(_ mode: VideoMode, layout: CaptureLayout, seconds: Double, keeps: Bool = false, endReason: String = "user",
                isTry: Bool = false, while body: (UUID) async throws -> Void) async throws -> BenchTake {
        try await setUp(.video(mode), layout: layout)
        let plan = TakePlan(mode: mode, stop: .mm24, fileName: "", usesProStorage: mode.codec.usesProStorage, recordsAudio: true)
        return try await take(plan, layout: layout, seconds: seconds, keeps: keeps, endReason: endReason, isTry: isTry) { plan, url in
            do {
                try await self.camera { try await $0.startRecording(plan, to: url) }
            } catch {
                if CameraError.isLayoutFault(error) {
                    self.keep(LayoutTrial(check: self.id, mode: mode, layout: layout.rawValue, outcome: .broken))
                }
                throw error
            }
        } while: {
            try await body(plan.id)
        } stop: {
            try await self.camera { try await $0.stopRecording(reason: "user") }
        }
    }

    /// The camera ended this take by itself.
    func hasEnded(_ id: UUID) -> Bool { snapshot.endedTake?.plan.id == id }

    /// Everything around a take that is the same for each kind of recorder.
    func take(_ plan: TakePlan, layout: CaptureLayout, seconds: Double, keeps: Bool, endReason: String = "user", isTry: Bool = false,
              start: (TakePlan, URL) async throws -> Void, while body: () async throws -> Void,
              stop: () async throws -> TakeResult) async throws -> BenchTake {
        guard model.takes.status == .idle else { throw BenchProblem("Another take is running.") }
        try await checkSpace(for: plan.mode, seconds: seconds)
        let store = TakeStore(folders: model.environment.folders)
        let place = try await store.open(draft(plan))
        await noteUnfinishedTake([place.movie, place.sidecar])
        do {
            try await start(place.record.plan, place.movie)
        } catch {
            await remove(place, from: store)
            throw error
        }
        var interruption: (any Error)?
        do { try await body() } catch { interruption = error }

        say("Closing the file.")
        let stopped = ContinuousClock.now
        let result: TakeResult
        do { result = try await stop() } catch {
            await remove(place, from: store)
            throw interruption ?? error
        }
        let closed = ContinuousClock.now
        // Skipped, so nobody wants to know how good it was.
        if let interruption {
            await remove(place, from: store)
            throw interruption
        }

        say("Checking the file.")
        var take = BenchTake(check: id, layout: layout.rawValue, wantedSeconds: seconds * tools.pace, result: result,
                             stopToClosedSeconds: endReason == "user" ? (closed - stopped) / .seconds(1) : nil)
        do {
            take.readBack = try await BenchFileReader.read(place.movie, rate: plan.mode.rate)
        } catch {
            take.readBackError = error.localizedDescription
        }
        take.problems = BenchRules.problems(of: take, endReason: endReason)
        var trial = LayoutTrial(take, unrelated: Self.unrelated)
        // A take that is meant to be cut off proves the file and not the layout, and own Log isn't the camera's layout.
        if endReason != "user" || layout == .rawDual && !plan.mode.isRAW { trial = nil }
        keep(take, trial: trial)
        if !isTry { take.problems.forEach(problem) }

        if plan.mode.isRAW, take.readBack != nil { await noteRAWFrame(of: place.movie, layout: layout) }
        if keeps, !isTry || (take.readBack != nil && !result.endReason.hasPrefix("error")) {
            await noteUnfinishedTake(nil)
            var record = place.record
            record.result = result
            do { try await store.save(record, to: place.sidecar) } catch {
                Log.error(.bench, "take details not completed", ["error": "\(error)"])
            }
        } else {
            await remove(place, from: store)
        }
        if plan.usesProStorage { try await refill() }
        try Task.checkCancellation()
        return take
    }

    /// The take before may still be moving out of the reserved space, or the space is being filled up again.
    private func checkSpace(for mode: VideoMode, seconds: Double) async throws {
        let usesProStorage = mode.codec.usesProStorage
        let storage = model.environment.proStorage
        if usesProStorage {
            say("Waiting for the storage.")
            _ = try await eventually(30) { storage.state.status != .busy }
        }
        let settings = model.settings
        func gate() -> RecordGate {
            RecordGate.check(mode: mode, usesProStorage: usesProStorage, storage: storage.state,
                             freeDiskBytes: model.environment.takeTools.freeBytes() ?? .max,
                             measuredBytesPerSecond: settings.bytesPerSecond[mode.settingsKey], isRecording: false)
        }
        if case .blocked(.reservedSpaceLow, _) = gate() { try await refill() }
        switch gate() {
        case .ready(let left?) where left < seconds + 5: throw BenchSkip("There isn’t enough space for this recording.")
        case .ready: break
        case .blocked(let reason, _): throw BenchSkip(reason.text)
        case .stopNow: throw BenchSkip(RecordGate.Reason.reservedSpaceLow.text)
        }
    }

    private func refill() async throws {
        let storage = model.environment.proStorage
        say("Making room again.")
        if try await !finishes(within: 30, { await storage.replenish() }) {
            Log.warning(.bench, "refill takes longer than 30 seconds")
        } else if let problem = storage.refillProblem {
            note("refillError", problem)
        }
    }

    private func draft(_ plan: TakePlan) -> TakeSidecar {
        let device = DeviceInfo.current(), readout = snapshot.readout
        return TakeSidecar(plan: plan, startedAt: .now, appBuild: "\(AppInfo.version) (\(AppInfo.build))",
                           phoneModel: device.model, iosVersion: device.ios,
                           calibration: model.calibration.calibration(for: snapshot.stop.lens),
                           whiteBalance: .init(request: snapshot.whiteBalance, kelvin: readout?.kelvin ?? 0, tint: readout?.tint ?? 0))
    }

    private func remove(_ place: TakePlace, from store: TakeStore) async {
        do { try await store.delete([place.movie, place.sidecar]) } catch {
            Log.error(.bench, "test take not deleted", ["error": "\(error)"])
        }
        await noteUnfinishedTake(nil)
    }

    /// What an own Log mode needs to know, from the decoded file. The live frames are asked separately.
    private func noteRAWFrame(of movie: URL, layout: CaptureLayout) async {
        let name = "\(layout.rawValue).decoded"
        do {
            let (size, frame) = try await BenchFileReader.firstRAWFrame(of: movie)
            note("\(name).frame", size)
            note("\(name).missing", frame.missing.isEmpty ? "none" : frame.missing.joined(separator: ", "))
            for (key, value) in frame.attachments { note("\(name).\(key)", value) }
        } catch {
            // Own Log needs the live frames more than this file, and says so itself. The take is good either way.
            note("\(name).error", "\(error)")
        }
    }
}

/// Follows the preview's own numbers during a check.
@MainActor struct BenchPreviewMeter {
    private let preview: any PreviewRendering
    private let start: PreviewStats
    private let began = ContinuousClock.now
    private var last: PreviewStats
    private var lastTime = ContinuousClock.now
    private(set) var milliseconds: [Double] = []
    /// Frames drawn in the worst second.
    private(set) var worstSecond: Double?

    init(_ preview: any PreviewRendering) {
        self.preview = preview
        start = preview.stats()
        last = start
    }

    /// About once a second.
    mutating func look() {
        let now = preview.stats(), time = ContinuousClock.now
        let seconds = (time - lastTime) / .seconds(1)
        guard seconds > 0.5 else { return }
        if now.gpuMilliseconds > 0 { milliseconds.append(now.gpuMilliseconds) }
        worstSecond = min(worstSecond ?? .infinity, Double(now.drawn - last.drawn) / seconds)
        (last, lastTime) = (now, time)
    }

    var drawn: Int { preview.stats().drawn - start.drawn }
    var skipped: Int { preview.stats().skipped - start.skipped }
    var drawnPerSecond: Double { Double(drawn) / max((ContinuousClock.now - began) / .seconds(1), 0.001) }

    func note(in bench: BenchContext, _ prefix: String = "") {
        func name(_ text: String) -> String { prefix.isEmpty ? text : prefix + "." + text }
        bench.note(name("drawn"), drawn)
        bench.note(name("skipped"), skipped)
        bench.note(name("drawnPerSecond"), drawnPerSecond)
        if let worstSecond { bench.note(name("drawnWorstSecond"), worstSecond) }
        guard let slowest = milliseconds.max() else { return }
        bench.note(name("gpuMedianMs"), BayerBenchmarkResult.percentile(0.5, of: milliseconds))
        bench.note(name("gpuWorstMs"), slowest)
    }
}
