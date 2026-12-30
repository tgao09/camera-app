import CamCore
import Foundation

/// 6, 7 and 8. The main way to record, the fallback, and the one without reserved space.
struct LogTakeCheck: BenchCheck {
    let id: Int
    let name: String
    let title: String
    let layout: CaptureLayout
    let codec: VideoCodec
    let estimatedSeconds = 40.0

    var instruction: String {
        switch id {
        case 6: "The app records 20 seconds in its best quality and then checks every frame of the file. Move the phone slowly and say a few words, so there is something to see and hear."
        case 7: "The same recording again, this time made by iOS itself. The picture may look flat. That is normal."
        default: "The same again as a much smaller file, which works without the reserved space."
        }
    }

    func measure(_ bench: BenchContext) async throws {
        let mode = FormatChoice.standardMode(.log2, codec: codec)
        let take = try await bench.record(mode, layout: layout, seconds: 20, keeps: id == 6 && bench.keepsClips) { take in
            if let facts = try? await bench.camera({ await $0.diagnostics() }) { bench.note("hardwareCost", facts.hardwareCost) }
            var meter = BenchPreviewMeter(bench.model.environment.preview)
            try await bench.wait(20, "Recording.", each: { meter.look() }, until: { bench.hasEnded(take) })
            // Without live frames there is nothing to draw.
            if layout != .movieFile { meter.note(in: bench, "preview") }
        }
        bench.note(take)
    }
}

extension BenchContext {
    /// The main numbers of a take, so that the check can be read without looking at the takes.
    func note(_ take: BenchTake, _ prefix: String = "") {
        func name(_ text: String) -> String { prefix.isEmpty ? text : prefix + "." + text }
        note(name("frames"), take.result.videoFrames)
        note(name("dropped"), take.result.droppedFrames)
        note(name("failedAppends"), take.result.failedAppends)
        note(name("endReason"), take.result.endReason)
        if let seconds = take.stopToClosedSeconds { note(name("stopToClosedSeconds"), seconds) }
        if let file = take.readBack { note(name("bytesPerSecond"), file.bytesPerSecond) }
    }
}

/// 9. The whole sensor: small as Log, full size as RAW, with the iris moving.
struct OpenGateCheck: BenchCheck {
    let id = 9, name = "Open gate"
    let title = "Record the whole sensor"
    let instruction = "Two or three short recordings that use the full height of the sensor, because the app looks for a way to record RAW without a drive. The iris, the opening in the lens, closes a little in between, and you may see the picture change. You don’t need to do anything."
    let estimatedSeconds = 80.0

    /// How RAW may get into the phone. iOS documents neither, so the second is only tried when the first fails.
    private static let rawLayouts = [CaptureLayout.rawDual, .movieFile]

    func measure(_ bench: BenchContext) async throws {
        let log = try await bench.part("log") {
            let mode = FormatChoice.standardMode(.log2OpenGate)
            _ = try await take("log", mode, .singleStream, movesIris: false, keeps: false, isTry: false, bench)
        }
        let raw = try await recordRAW(bench)
        if let log, raw != nil { throw log }
    }

    /// Returns the reason when no way could be tried, which is no failure.
    private func recordRAW(_ bench: BenchContext) async throws -> BenchSkip? {
        var problems: [String] = [], skip: BenchSkip?
        for layout in Self.rawLayouts {
            let name = layout.rawValue
            do {
                let take = try await take(name, FormatChoice.standardMode(.rawOpenGate), layout, movesIris: true, keeps: bench.keepsClips, isTry: true, bench)
                // A take with a flaw still shows that iOS allows this way.
                if !take.result.endReason.hasPrefix("error"), take.readBack != nil {
                    bench.note("rawWay", name)
                    take.problems.forEach(bench.problem)
                    return nil
                }
                problems += take.problems.map { "\(name): \($0)" }
            } catch let error as BenchSkip {
                bench.note("\(name).skipped", error.localizedDescription)
                skip = error
            } catch let error where !(error is CancellationError) {
                bench.note("\(name).error", "\(error)")
                problems.append("\(name): \(error.localizedDescription)")
            }
        }
        bench.note("rawWay", "none")
        problems.forEach(bench.problem)
        return problems.isEmpty ? skip : nil
    }

    private func take(_ name: String, _ mode: VideoMode, _ layout: CaptureLayout, movesIris: Bool, keeps: Bool,
                      isTry: Bool, _ bench: BenchContext) async throws -> BenchTake {
        try await bench.watching { frames in
            if layout == .rawDual {
                // Looked at before the take, because own Log needs these values even if iOS refuses to record RAW.
                try await bench.setUp(.video(mode), layout: layout)
                _ = try await bench.eventually(3) { frames.raw != nil && frames.packing != nil }
                noteLive(frames, bench)
            }
            let take = try await bench.record(mode, layout: layout, seconds: 10, keeps: keeps, isTry: isTry) { take in
                @MainActor func iris() -> Double { bench.snapshot.readout?.aperture ?? 0 }
                if movesIris { bench.model.camera.setIris(.manual(2.8)) }
                try await bench.wait(5, "Recording \(name).", until: { bench.hasEnded(take) })
                if movesIris {
                    bench.note("\(name).irisFirst", iris())
                    bench.model.camera.setIris(.manual(4))
                }
                try await bench.wait(5, "Recording \(name).", until: { bench.hasEnded(take) })
                if movesIris, !bench.hasEnded(take) {
                    bench.note("\(name).irisSecond", iris())
                    if !BenchRules.isClose(iris(), to: 4) { bench.problem("\(name): the iris didn’t move during the take.") }
                }
            }
            bench.model.camera.setIris(.auto)
            bench.note(take, name)
            if layout == .rawDual { noteLive(frames, bench) }
            return take
        }
    }

    private func noteLive(_ frames: BenchFrames, _ bench: BenchContext) {
        guard let raw = frames.raw else { return }
        bench.note("live.missing", raw.missing.isEmpty ? "none" : raw.missing.joined(separator: ", "))
        bench.note("live.packing", frames.packing.map { "\($0)" } ?? "unknown")
        for (key, value) in raw.attachments { bench.note("live.\(key)", value) }
    }
}

/// 12. Whether the phone can develop the sensor's own data fast enough, and stays cool.
struct OwnLogCheck: BenchCheck {
    let id = 12, name = "Own Log speed"
    let title = "Speed test, 4 minutes"
    let instruction = "The app works as hard as it can for four minutes. The phone gets warm. Put it down with the camera facing something bright, and take a break."
    let estimatedSeconds = 270.0

    func measure(_ bench: BenchContext) async throws {
        try await bench.setUp(.video(FormatChoice.standardMode(.rawOpenGate)), layout: .rawDual)
        let developer = try BayerDeveloper()
        let alone = try await run(BayerBenchmark(developer: developer), 180, "Developing.", bench)
        note(alone, "alone", bench)
        if alone.developed == 0 { bench.problem("No RAW frame was developed.") }
        if alone.gpu95thMs >= BenchRules.mostDevelopMs { bench.problem("Developing a frame takes up to \(Int(alone.gpu95thMs)) ms.") }
        if alone.missed > 0 { bench.problem("\(alone.missed) frames were missed.") }
        if alone.heat.contains(where: { ![.nominal, .fair].contains($0.level) }) { bench.problem("The phone got too hot.") }

        for codec in [VideoCodec.hevc10, .proRes422HQ] {
            // How fast it develops is known by now, and that is the main question.
            try await bench.part(codec.rawValue) { try await record(codec, developer, bench) }
        }
    }

    private func run(_ benchmark: BayerBenchmark, _ seconds: Double, _ text: String,
                     _ bench: BenchContext) async throws -> BayerBenchmarkResult {
        bench.model.addFrameConsumer(benchmark)
        defer { bench.model.removeFrameConsumer(benchmark) }
        let seconds = seconds * bench.tools.pace
        async let result = benchmark.run(seconds: seconds)
        // The benchmark measures its own time. This only counts down on the screen.
        try await bench.wait(seconds / bench.tools.pace, text)
        return try await result
    }

    /// The frames are made by the app, so the camera's own recorder can't take them, and this check runs one itself.
    private func record(_ codec: VideoCodec, _ developer: BayerDeveloper, _ bench: BenchContext) async throws {
        // Called plain Log here, because the recorder for own Log would develop the RAW frames a second time.
        var mode = FormatChoice.standardMode(.ownLogOpenGate, codec: codec)
        mode.source = .log2
        let plan = TakePlan(mode: mode, stop: .mm24, fileName: "", usesProStorage: codec.usesProStorage, recordsAudio: false)
        let recorder = try bench.model.environment.recorderFactory(plan, .singleStream)
        let benchmark = BayerBenchmark(developer: developer, codec: codec, recorder: recorder)
        let setup = RecorderSetup(videoSettings: OwnLogFrames.videoSettings(for: mode), metadata: [], timeScale: 24_000, rotationDegrees: 0,
                                  movieOutput: nil)
        let take = try await bench.take(plan, layout: .rawDual, seconds: 30, keeps: false) { plan, url in
            try await recorder.start(plan, to: url, setup: setup)
        } while: {
            let result = try await run(benchmark, 30, "Developing and recording.", bench)
            note(result, codec.rawValue, bench)
        } stop: {
            try await Task { try await recorder.stop(reason: "user") }.value
        }
        bench.note(take, codec.rawValue)
    }

    private func note(_ result: BayerBenchmarkResult, _ name: String, _ bench: BenchContext) {
        bench.note("\(name).developed", result.developed)
        bench.note("\(name).missed", result.missed)
        bench.note("\(name).missingFromCamera", result.missingFromCamera)
        bench.note("\(name).skippedBusy", result.skippedBusy)
        bench.note("\(name).failed", result.failed)
        bench.note("\(name).gpuMedianMs", result.gpuMedianMs)
        bench.note("\(name).gpu95thMs", result.gpu95thMs)
        bench.note("\(name).heat", result.heat.map { "\(Int($0.seconds)):\($0.level.rawValue)" }.joined(separator: " "))
        bench.note("\(name).copiesInput", result.copiesInput)
        bench.note("\(name).hasColorValues", result.hasColourValues)
        if let first = result.secondsToFirstFrame { bench.note("\(name).secondsToFirstFrame", first) }
        if let battery = result.batteryUsed { bench.note("\(name).batteryUsed", battery) }
        if let error = result.lastError { bench.note("\(name).lastError", error) }
    }
}

/// 15. A take must survive the phone being locked.
struct InterruptionCheck: BenchCheck {
    let id = 15, name = "Interruption"
    let title = "Lock the phone while recording"
    let instruction = "Tap Start. When the app says so, press the side button to lock the phone, wait five seconds, unlock it and come back here. The app then checks that the recording is safe."
    let estimatedSeconds = 40.0
    let expectsLeaving = true

    func measure(_ bench: BenchContext) async throws {
        // Without reserved space, the small file has to do. It is closed in the same way.
        let isReady = bench.model.environment.proStorage.state.status == .ready
        let mode = FormatChoice.standardMode(.log2, codec: isReady ? .proRes422HQ : .hevc10)
        let take = try await bench.record(mode, layout: bench.bestLayout(for: mode), seconds: 3, endReason: "interrupted") { take in
            try await bench.wait(4, "Recording. Don’t lock the phone yet.", until: { bench.hasEnded(take) })
            bench.say("Lock the phone now with the side button. Wait five seconds, then unlock it.")
            guard try await bench.eventually(90, { bench.hasEnded(take) }) else {
                throw BenchProblem("The phone wasn’t locked.")
            }
            // The take can end a moment before the app hears of the lock, and long before the phone is unlocked. While it is
            // locked the camera can't run and files may not be readable, so everything else waits.
            guard try await bench.eventually(5, { bench.hasLeftApp }) else { throw BenchProblem("The take ended, but the app was never left.") }
            _ = try await bench.eventually(3600) { bench.isInFront }
            bench.say("Welcome back.")
            if try await !bench.eventually(20, { bench.snapshot.phase == .running }) {
                bench.problem("The camera didn’t come back after unlocking.")
            }
        }
        bench.note(take)
    }
}
