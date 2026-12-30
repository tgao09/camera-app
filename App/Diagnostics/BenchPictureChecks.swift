import CamCore
import Foundation
import ImageIO

/// 10. What the person sees while filming.
struct PreviewCheck: BenchCheck {
    let id = 10, name = "Preview"
    let title = "The live picture"
    let instruction = "Point the phone at a room with a lamp in the picture. After 20 seconds, the app asks you two questions about what you see. Red stripes mark what is too bright to record."
    let estimatedSeconds = 60.0

    private static let look = "film.day250.print83"

    func measure(_ bench: BenchContext) async throws {
        try await bench.setUp(.video(FormatChoice.standardMode(.log2)), layout: .singleStream)
        let looks = bench.model.looks, scopes = bench.model.scopes
        // The app remembers all of these, so a crash must not leave them changed.
        await bench.rememberView()
        defer { bench.putBackView() }
        looks.videoLook = nil
        scopes.showsFalseColour = false
        scopes.showsZebras = true
        scopes.showsHistogram = true
        try await Task.sleep(for: .seconds(1 * bench.tools.pace))

        try await measure(20, "Measuring the picture.", "", bench)
        try await ask("Does the color look right, like in Apple’s camera?", "The color looks wrong.", bench)
        try await ask("Are the red stripes on the lamp, and only on very bright things?", "The stripes are in the wrong place.", bench)

        guard let look = looks.looks.first(where: { $0.id == Self.look }) else {
            bench.note("look", "missing")
            return
        }
        looks.videoLook = look
        // The first use of a look prepares it, and the plain picture stays on until then.
        try await Task.sleep(for: .seconds(4 * bench.tools.pace))
        try await measure(10, "Measuring a film look.", "look", bench)
    }

    /// Notes all numbers under `prefix`, and compares them with the pass rules.
    private func measure(_ seconds: Double, _ text: String, _ prefix: String, _ bench: BenchContext) async throws {
        var meter = BenchPreviewMeter(bench.model.environment.preview)
        var histogram: [Double] = []
        try await bench.wait(seconds, text, each: {
            meter.look()
            if let time = bench.model.scopes.histogram?.gpuMilliseconds { histogram.append(time) }
        })
        meter.note(in: bench, prefix)
        if meter.milliseconds.isEmpty { bench.isUnsure = true }
        let name = prefix.isEmpty ? "" : "With a look: "
        if let slowest = histogram.max() { bench.note(prefix.isEmpty ? "histogramWorstMs" : "\(prefix).histogramWorstMs", slowest) }
        if let slowest = meter.milliseconds.max(), slowest >= BenchRules.mostPreviewMs {
            bench.problem("\(name)drawing a frame takes \(String(format: "%.1f", slowest)) ms.")
        }
        let least = BenchRules.leastPreviewShare * 24, drawn = meter.drawnPerSecond
        // A second measured by a timer can miss one more frame than the picture did.
        if drawn < least || (meter.worstSecond ?? least) < least - 1 {
            bench.problem("\(name)only \(String(format: "%.1f", drawn)) frames were drawn each second, \(String(format: "%.1f", meter.worstSecond ?? drawn)) in the worst one.")
        }
    }

    private func ask(_ question: String, _ problem: String, _ bench: BenchContext) async throws {
        switch try await bench.ask(question, ["Yes", "No", "Not sure"]) {
        case "Yes": break
        case "No": bench.problem(problem)
        default: bench.isUnsure = true
        }
    }
}

/// 11. Where each lens really clips.
struct ClipPointCheck: BenchCheck {
    let id = 11, name = "Clip point"
    let title = "Where white begins"
    let instruction = "Hold the phone close to a bright lamp, so that the lamp fills the middle of the picture. A frame on the screen turns green when it is right. Then hold still for about a minute."
    let estimatedSeconds = 90.0

    func measure(_ bench: BenchContext) async throws {
        guard try await measure(.wide24, bench) else { throw BenchSkip("The 24 mm lens wasn’t measured.") }
        for lens in [Lens.ultraWide13, .tele100] {
            let name = "\(lens.baseStop.rawValue) mm"
            guard try await bench.ask("Measure the \(name) lens too? It takes another minute.", ["Yes", "No"]) == "Yes" else { continue }
            _ = try await measure(lens, bench)
        }
    }

    /// False when the person gave up on this lens.
    private func measure(_ lens: Lens, _ bench: BenchContext) async throws -> Bool {
        let calibration = bench.model.calibration, name = lens.rawValue
        while true {
            do {
                bench.say("Measuring the \(lens.baseStop.rawValue) mm lens.")
                let record = try await bench.tools.calibrate(lens, bench.model)
                calibration.use(record)
                calibration.close()
                bench.note("\(name).calibrated", true)
                bench.note("\(name).points", record.points.count)
                bench.note("\(name).notes", record.calibration.notes.joined(separator: " "))
                if let raw = record.rawCheck { bench.note("\(name).raw", raw) }
                return true
            } catch {
                calibration.close()
                try Task.checkCancellation()
                // Its own Cancel button ends only this try.
                let reason = error is CancellationError ? "Stopped." : error.localizedDescription
                bench.note("\(name).calibrated", false)
                bench.note("\(name).error", "\(error)")
                if try await bench.ask("\(reason) Try again?", ["Try again", "Go on without it"]) != "Try again" { return false }
            }
        }
    }
}

/// 13. Whether each kind of photo comes in the size and with the exposure that was asked for.
struct PhotosCheck: BenchCheck {
    let id = 13, name = "Photos"
    let title = "Twelve test photos"
    let instruction = "Lean the phone against something, so that a plain wall or a sheet of paper fills the middle and a lamp is in a corner of the picture. The app then takes twelve photos by itself. They are not kept."
    let estimatedSeconds = 60.0

    private static let exposure = ExposureRequest(shutterSeconds: .manual(1.0 / 60), iso: .manual(200))

    func measure(_ bench: BenchContext) async throws {
        var cards: [PhotoMode: (card: DevelopRAW.Card, light: Double)] = [:]
        for stop in [FocalStop.mm24, .mm13, .mm100] {
            for mode in PhotoMode.allCases {
                let name = "mm\(stop.rawValue).\(mode.rawValue)"
                try await bench.part(name) {
                    let photo = try await take(mode, stop, Self.exposure, name, bench)
                    if stop == .mm24, mode != .heif48 { cards[mode] = try await card(of: photo, name, bench) }
                }
            }
        }
        if let proRAW = cards[.proRAW48], let bayer = cards[.bayer12] {
            // What remains when the camera's own differences in exposure are taken out.
            let offset = bayer.card.stops(to: proRAW.card) - log2(proRAW.light / bayer.light)
            bench.note("bayerOffsetEV", offset)
        }
        for stop in [FocalStop.mm48, .mm200] {
            let name = "mm\(stop.rawValue).\(PhotoMode.proRAW48.rawValue)"
            try await bench.part(name) {
                _ = try await take(.proRAW48, stop, Self.exposure, name, bench)
            }
        }
        // A shutter longer than a frame of the live picture is set up in another way.
        let name = "longShutter"
        try await bench.part(name) {
            var exposure = Self.exposure
            exposure.shutterSeconds = .manual(1.0 / 15)
            _ = try await take(.bayer12, .mm24, exposure, name, bench)
        }
        // Without plain RAW, the report should say what iOS would offer in other setups. Last, because the camera has to
        // be set up again afterwards.
        if cards[.bayer12] == nil, let camera = bench.model.environment.camera as? any BenchProbing {
            try await bench.part("rawTypes") {
                bench.say("Asking which kinds of RAW there are.")
                try await bench.setUp(.photo(.proRAW48))
                for (setup, types) in await camera.photoRAWTypes() { bench.note("rawTypes.\(setup)", types) }
            }
        }
    }

    private func take(_ mode: PhotoMode, _ stop: FocalStop, _ exposure: ExposureRequest, _ name: String,
                      _ bench: BenchContext) async throws -> CapturedPhoto {
        bench.say("Taking a photo, \(stop.rawValue) mm.")
        try await bench.setUp(.photo(mode), stop: stop)
        bench.model.camera.setExposure(exposure)
        let shutter = exposure.shutterSeconds.manualValue ?? 0, iso = exposure.iso.manualValue ?? 0
        // The camera waits for the exposure by itself. This is only so that it has heard of it.
        _ = try await bench.eventually(2) {
            bench.snapshot.readout.map { BenchRules.isClose($0.shutterSeconds, to: shutter) && BenchRules.isClose($0.iso, to: iso) } ?? false
        }
        let began = ContinuousClock.now
        let photo = try await bench.camera { try await $0.capturePhoto(mode, turn: nil) }
        try Task.checkCancellation()
        bench.note("\(name).seconds", (ContinuousClock.now - began) / .seconds(1))
        bench.note("\(name).bytes", photo.fileData.count)
        bench.note("\(name).announced", "\(photo.width)x\(photo.height)")
        bench.note("\(name).shutter", photo.info.shutterSeconds)
        bench.note("\(name).iso", photo.info.iso)
        bench.note("\(name).aperture", photo.info.aperture)
        bench.note("\(name).exposureChanged", photo.wasExposureChanged)

        let wanted = mode == .bayer12 ? (width: 4032, height: 3024) : (width: 8064, height: 6048)
        if let file = Self.size(of: photo.fileData) {
            bench.note("\(name).size", "\(file.width)x\(file.height)")
            bench.note("\(name).orientation", file.orientation)
            // The file of a RAW photo may count a few rows of the sensor's edge.
            // With a crop, iOS may deliver a smaller picture. Its size is noted, and nothing was promised about it.
            let isRight = BenchRules.isClose(Double(file.width), to: Double(wanted.width))
                && BenchRules.isClose(Double(file.height), to: Double(wanted.height))
            if stop.zoomFactor == 1, !isRight {
                bench.problem("\(name) is \(file.width)x\(file.height).")
            }
        } else {
            bench.problem("\(name) can’t be read.")
        }
        if mode == .bayer12, !BenchRules.isClose(photo.info.shutterSeconds, to: shutter) || !BenchRules.isClose(photo.info.iso, to: iso) {
            bench.problem("\(name) was taken with 1/\(Int((1 / max(photo.info.shutterSeconds, 0.0001)).rounded())) s and ISO \(Int(photo.info.iso)).")
        }
        return photo
    }

    private static func size(of file: Data) -> (width: Int, height: Int, orientation: Int)? {
        guard let source = CGImageSourceCreateWithData(file as CFData, nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int else { return nil }
        // In a DNG with a preview, the primary picture is the preview. The file itself knows the photo's size.
        let real = TIFFPhotoSize.largest(in: file) ?? (width, height)
        return (real.0, real.1, facts[kCGImagePropertyOrientation] as? Int ?? 1)
    }

    private static func text(_ tones: [Double]) -> String {
        tones.map { String(format: "%.4f", $0) }.joined(separator: " ")
    }

    /// How bright the middle of the photo becomes when it is developed, and how much light the camera let in for it.
    private func card(of photo: CapturedPhoto, _ name: String, _ bench: BenchContext) async throws -> (card: DevelopRAW.Card, light: Double) {
        bench.say("Developing it.")
        let url = FileManager.default.temporaryDirectory.appending(path: "bench-\(UUID().uuidString).dng")
        let (card, stretched, facts, file) = try await Task.detached {
            defer { try? FileManager.default.removeItem(at: url) }
            try photo.fileData.write(to: url)
            return (try DevelopRAW.card(in: url, mode: photo.mode, whiteBalance: photo.whiteBalance),
                    try DevelopRAW.card(in: url, mode: photo.mode, whiteBalance: photo.whiteBalance, highlightRange: 2),
                    DevelopRAW.facts(try DevelopRAW.open(url, mode: photo.mode, whiteBalance: photo.whiteBalance)),
                    DevelopRAW.fileFacts(url))
        }.value
        bench.note("\(name).cardRed", card.red)
        bench.note("\(name).cardGreen", card.green)
        bench.note("\(name).cardBlue", card.blue)
        bench.note("\(name).brightest", card.brightest)
        bench.note("\(name).decoder", facts)
        bench.note("\(name).file", file)
        bench.note("\(name).tones", Self.text(card.tones))
        // The same file as iOS stretches it for a brighter screen. Where the two part, the curve of one begins.
        bench.note("\(name).stretchedTones", Self.text(stretched.tones))
        bench.note("\(name).stretchedCardGreen", stretched.green)
        bench.note("\(name).stretchedBrightest", stretched.brightest)
        let info = photo.info
        return (card, max(info.iso * info.shutterSeconds / max(info.aperture * info.aperture, 0.01), 1e-9))
    }
}

/// 14. Whether the film engine is fast enough for the live picture. Its result decides which looks the app uses.
struct FilmEngineCheck: BenchCheck {
    static let id = 14
    /// The value that `BenchRunner` reads: "yes" or "no".
    static let verdict = "isGoodForLive"

    var id: Int { Self.id }
    let name = "Film engine"
    let title = "The film looks"
    let instruction = "The app draws test pictures with three film looks and measures how long they take. You don’t need to do anything."
    let estimatedSeconds = 80.0

    func measure(_ bench: BenchContext) async throws {
        #if canImport(FilmEngineC)
        // A phone still hot from the speed test would give the engine a bad name.
        bench.say("Letting the phone cool down.")
        let isCool = try await bench.eventually(120 * bench.tools.pace) { [.nominal, .fair].contains(bench.snapshot.thermal) }
        bench.say("Measuring. This takes about a minute.")
        let isShort = bench.tools.pace < 1
        let result = try await FilmEngineProbe.run(looks: bench.model.looks.looks, frames: isShort ? 4 : 240,
                                                   stillWidth: isShort ? 1024 : 4032, stillHeight: isShort ? 768 : 3024)
        try Task.checkCancellation()        // the measuring itself can't be stopped
        for speed in result.speeds {
            bench.note("\(speed.look).\(speed.height).medianMs", speed.medianMilliseconds)
            bench.note("\(speed.look).\(speed.height).slowMs", speed.slowMilliseconds)
        }
        bench.note("stillMs", result.stillMilliseconds)
        bench.note("greyRampRises", result.greyRampRises)
        bench.note("greyRamp", result.greyRamp.map { String(format: "%.3f", $0) }.joined(separator: " "))
        bench.note("middleGreySpread", result.middleGreySpread)
        bench.note("worstBarEdge", result.worstBarEdge)
        guard isCool || result.isGoodForLive else {
            // Without a verdict, the app keeps its setting.
            bench.note("wasTooHot", true)
            bench.isUnsure = true
            return
        }
        bench.note(Self.verdict, result.isGoodForLive)
        if !result.isGoodForLive { bench.problem("The film engine is too slow or draws wrong colors, so the simpler film looks are used.") }
        #else
        throw BenchSkip("The film engine isn’t in this build. WP-30 adds it.")
        #endif
    }
}
