import CamCore
import Foundation

/// 1. Which modes exist.
struct FormatsCheck: BenchCheck {
    let id = 1, name = "Formats"
    let title = "What the cameras offer"
    let instruction = "The app asks the three rear cameras which sizes and speeds they have. You don’t need to do anything."
    let estimatedSeconds = 5.0

    func measure(_ bench: BenchContext) async throws {
        try await bench.setUp(.video(FormatChoice.standardMode(.log2)))
        let facts = try await bench.camera { await $0.diagnostics() }
        for lens in Lens.allCases {
            let formats = facts.formats.filter { $0.lens == lens }
            bench.note("\(lens.rawValue).formats", formats.count)
            bench.note("\(lens.rawValue).videoModes", FormatChoice.videoModes(in: formats).map(\.settingsKey).joined(separator: " "))
            bench.note("\(lens.rawValue).photoModes", FormatChoice.photoModes(in: formats).map(\.rawValue).joined(separator: " "))
            if formats.isEmpty { bench.problem("The \(lens.name) camera lists no formats.") }
        }
        let wide = FormatChoice.videoModes(in: facts.formats.filter { $0.lens == .wide24 })
        for source in [VideoMode.Source.log2, .log2OpenGate, .rawOpenGate] where !wide.contains(where: { $0.source == source }) {
            bench.problem("The 24 mm camera doesn’t offer \(source.rawValue).")
        }
    }
}

/// 2. Which values can be set by hand, together or alone, and how fast.
struct ControlsCheck: BenchCheck {
    let id = 2, name = "Controls"
    let title = "Setting values by hand"
    let instruction = "The app changes brightness, focus and color by itself, so the picture jumps around. Point the phone at a normally lit room and hold it still."
    let estimatedSeconds = 45.0

    func measure(_ bench: BenchContext) async throws {
        try await bench.setUp(.video(FormatChoice.standardMode(.log2)))
        guard let lens = bench.snapshot.capabilities else { throw BenchProblem("The camera didn’t describe its lens.") }
        try await bench.watching { frames in
            guard try await bench.eventually(3, { frames.newest != nil }) else { throw BenchProblem("No frames arrived.") }
            let stops = lens.apertureStops
            if stops.count > 1 {
                for value in [stops[stops.count / 2], stops[stops.count - 1], stops[0]] {
                    try await exposure("iris", value, bench, { $0.aperture = .manual(value) }) { frames.newest?.aperture }
                }
            } else {
                bench.note("iris", "fixed")
            }
            // Never first the value that auto likes, or the change would look instant.
            for value in [1.0 / 100, 1.0 / 48, 1.0 / 400] {
                try await exposure("shutter", value, bench, { $0.shutterSeconds = .manual(value) }) { frames.newest?.shutterSeconds }
            }
            let lowest = max(100, lens.isoRange.lowerBound)
            for value in [4 * lowest, lowest, 8 * lowest].map({ min($0, lens.isoRange.upperBound) }) {
                try await exposure("iso", value, bench, { $0.iso = .manual(value) }) { frames.newest?.iso }
            }
            try await allByHand(bench, frames)
        }
        bench.model.camera.setExposure(ExposureRequest())

        for value in [0.2, 0.5, 0.8] {
            bench.model.camera.setFocus(.manual(value))
            try await time("focus", value, bench, isThere: { abs($0 - value) < 0.02 }) { bench.snapshot.readout?.lensPosition }
        }
        bench.model.camera.setFocus(.continuous)
        for value in [3200.0, 5600, 7500] {
            bench.model.camera.setWhiteBalance(.manual(kelvin: value, tint: 0))
            try await time("kelvin", value, bench, isThere: { BenchRules.isClose($0, to: value) }) { bench.snapshot.readout?.kelvin }
        }
        bench.model.camera.setWhiteBalance(.auto)

        bench.say("Asking which combinations are allowed.")
        if let camera = bench.model.environment.camera as? any BenchProbing {
            for (name, answer) in await camera.exposureMixes() { bench.note(name, answer) }
        }
    }

    /// One value by hand, the others on auto.
    private func exposure(_ name: String, _ value: Double, _ bench: BenchContext, _ change: (inout ExposureRequest) -> Void,
                          read: () -> Double?) async throws {
        var request = ExposureRequest()
        change(&request)
        bench.model.camera.setExposure(request)
        try await time(name, value, bench, isThere: { BenchRules.isClose($0, to: value) }, read: read)
        if let change = bench.snapshot.exposureChange {
            bench.note("\(name).madeManual", change.madeManual.map(\.rawValue).joined(separator: " "))
            if change.wasRefused { bench.note("\(name).refused", true) }
        }
    }

    /// How long until the pictures themselves, or the lens, show the new value.
    private func time(_ name: String, _ value: Double, _ bench: BenchContext, isThere: (Double) -> Bool,
                      read: () -> Double?) async throws {
        bench.say("Trying \(name).")
        let began = ContinuousClock.now
        let arrived = try await bench.eventually(2) { read().map(isThere) ?? false }
        let label = "\(name).\(String(format: "%.4g", value))"
        bench.note("\(label).ms", arrived ? (ContinuousClock.now - began) / .milliseconds(1) : .nan)
        if let got = read() { bench.note("\(label).got", got) }
        if !arrived { bench.problem("\(name) didn’t reach \(String(format: "%.4g", value)).") }
        try await Task.sleep(for: .seconds(0.4 * bench.tools.pace))
    }

    /// iris, shutter and ISO together, which another app reports as refused.
    private func allByHand(_ bench: BenchContext, _ frames: BenchFrames) async throws {
        bench.say("Trying all three together.")
        let iris = bench.snapshot.capabilities.map { min(max(2.8, $0.apertureRange.lowerBound), $0.apertureRange.upperBound) } ?? 2.8
        let request = ExposureRequest(aperture: .manual(iris), shutterSeconds: .manual(1.0 / 48), iso: .manual(400))
        bench.model.camera.setExposure(request)
        let arrived = try await bench.eventually(2) {
            guard let now = frames.newest else { return false }
            return BenchRules.isClose(now.iso, to: 400) && BenchRules.isClose(now.shutterSeconds, to: 1.0 / 48)
                && BenchRules.isClose(now.aperture, to: iris)
        }
        let change = bench.snapshot.exposureChange
        let answer = change?.wasRefused == true ? "refused" : change != nil ? "changed" : arrived ? "accepted" : "accepted, not seen"
        bench.note("allByHand", answer)
        if answer != "accepted" { bench.problem("Iris, shutter and ISO can’t all be set by hand: \(answer).") }
    }
}

/// 3. Every way of connecting the camera, for 5 seconds each.
struct LayoutsCheck: BenchCheck {
    let id = 3, name = "Layouts"
    let title = "Ways to connect the camera"
    let instruction = "The app tries five ways of getting pictures from the camera. The screen may go black for a moment. You don’t need to do anything."
    let estimatedSeconds = 45.0

    func measure(_ bench: BenchContext) async throws {
        let log2 = CaptureMode.video(FormatChoice.standardMode(.log2)), raw = CaptureMode.video(FormatChoice.standardMode(.rawOpenGate))
        let trials: [(String, CaptureMode, CaptureLayout, FrameKind?)] = [
            ("singleStream", log2, .singleStream, .log2YCbCr), ("rawDual", raw, .rawDual, .bayer12),
            ("movieFile", log2, .movieFile, nil), ("movieFileRAW", raw, .movieFile, nil),
            ("photo", .photo(.proRAW48), .photo, .photoPreview),
        ]
        for (number, (name, mode, layout, kind)) in trials.enumerated() {
            do {
                bench.say("Trying way \(number + 1) of \(trials.count).")
                let began = ContinuousClock.now
                try await bench.setUp(mode, layout: layout)
                bench.note("\(name).startSeconds", (ContinuousClock.now - began) / .seconds(1))
                try await bench.watching { frames in
                    try await bench.wait(5, "Way \(number + 1) of \(trials.count).")
                    for seen in frames.kinds { note(frames.kind(seen), "\(name).\(seen)", in: bench) }
                    if let kind, frames.kind(kind).count == 0 { bench.problem("\(name) delivered no frames.") }
                    if let packing = frames.packing { bench.note("\(name).packing", "\(packing)") }
                }
                let facts = try await bench.camera { await $0.diagnostics() }
                bench.note("\(name).hardwareCost", facts.hardwareCost)
                bench.note("\(name).dropped", facts.droppedFrames)
                bench.note("\(name).codecs", facts.videoCodecs.joined(separator: " "))
                bench.note("\(name).pixelFormats", facts.outputPixelFormats.joined(separator: " "))
                bench.note("\(name).works", true)
            } catch let error where !(error is CancellationError) {
                // The others are still worth trying.
                bench.note("\(name).works", false)
                bench.note("\(name).error", "\(error)")
                bench.problem("\(name): \(error.localizedDescription)")
            }
        }
    }

    private func note(_ kind: BenchFrames.Kind, _ name: String, in bench: BenchContext) {
        bench.note("\(name).frames", kind.count)
        if let first = kind.first { bench.note("\(name).size", "\(first.width)x\(first.height) \(first.pixelFormat)") }
        bench.note("\(name).color", kind.colour)
        bench.note("\(name).exif", kind.withExif == kind.count ? "all" : kind.withExif == 0 ? "none" : "some")
        if let start = kind.firstPTS, kind.lastPTS > start {
            bench.note("\(name).framesPerSecond", Double(kind.count - 1) / (kind.lastPTS - start))
        }
    }
}

/// 4. The five buttons of the lens rail.
struct LensesCheck: BenchCheck {
    let id = 4, name = "Lenses"
    let title = "Changing lenses"
    let instruction = "The app switches through all five focal lengths. You don’t need to do anything."
    let estimatedSeconds = 20.0

    func measure(_ bench: BenchContext) async throws {
        try await bench.setUp(.video(FormatChoice.standardMode(.log2)))
        for stop in [FocalStop.mm13, .mm24, .mm100, .mm48, .mm200] {
            let name = "mm\(stop.rawValue)"
            bench.say("\(stop.rawValue) mm.")
            let began = ContinuousClock.now
            do {
                try await bench.camera { try await $0.select(stop) }
                try Task.checkCancellation()
                let now = await bench.newest()
                guard now.stop == stop, now.phase == .running else { throw BenchProblem("The lens didn’t change.") }
                bench.note("\(name).seconds", (ContinuousClock.now - began) / .seconds(1))
                if let capabilities = now.capabilities {
                    bench.note("\(name).irisStops", capabilities.apertureStops.map { String(format: "%.4g", $0) }.joined(separator: " "))
                    bench.note("\(name).zoomBeforeUpscale", capabilities.maxZoomBeforeUpscale)
                    bench.note("\(name).manualFocus", capabilities.supportsManualFocus)
                }
                try await Task.sleep(for: .seconds(1 * bench.tools.pace))
                if let readout = bench.snapshot.readout { bench.note("\(name).iris", readout.aperture) }
            } catch let error where !(error is CancellationError) {
                bench.note("\(name).error", "\(error)")
                bench.problem("\(stop.rawValue) mm: \(error.localizedDescription)")
            }
        }
    }
}

/// 5. Whether this way of installing the app allows Apple's fast reserved space.
struct StorageCheck: BenchCheck {
    let id = 5, name = "Pro Video Storage"
    let title = "The reserved space"
    let instruction = "Large videos go to a space that the phone keeps free for them, called Pro Video Storage. The app looks at it and asks iOS to fill it up once."
    let estimatedSeconds = 20.0

    func measure(_ bench: BenchContext) async throws {
        let storage = bench.model.environment.proStorage
        _ = try await bench.eventually(10) { storage.state.status != .busy }
        let state = storage.state
        bench.note("status", state.status.rawValue)
        bench.note("initialBytes", Double(state.initialBytes))
        bench.note("remainingBytes", Double(state.remainingBytes))
        bench.note("busyReasons", BenchFileReader.storageBusyReasons())
        if let free = bench.model.environment.takeTools.freeBytes() { bench.note("freeBytes", Double(free)) }
        switch state.status {
        case .ready: break
        case .notConfigured: throw BenchProblem("No space is reserved yet. Set it up in Settings and try again.")
        case .unsupported: throw BenchProblem("iOS offers this app no Pro Video Storage.")
        case .error: throw BenchProblem("iOS couldn’t read Pro Video Storage.")
        case .busy: throw BenchProblem("Pro Video Storage stayed busy.")
        }
        bench.say("Filling it up.")
        let began = ContinuousClock.now
        let isDone = try await bench.finishes(within: 60) { await storage.replenish() }
        bench.note("refillSeconds", isDone ? (ContinuousClock.now - began) / .seconds(1) : .infinity)
        bench.note("remainingAfterBytes", Double(storage.state.remainingBytes))
        // The space works without a refill, so a slow one is a note and not a failure.
        if !isDone { bench.note("refill", "not done within a minute") }
        else { bench.note("refill", storage.refillProblem ?? "done") }
    }
}
