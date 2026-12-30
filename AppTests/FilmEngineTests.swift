import CamCore
import Foundation
import Metal
import Synchronization
import Testing
@testable import ProCam

// MARK: Without the engine

@Test(.timeLimit(.minutes(1))) func framesGiveUpWhileAPrepareRuns() async throws {
    let gate = FilmEngineGate()
    let isInside = Mutex(false), mayLeave = DispatchSemaphore(value: 0)
    // Not a task: it blocks its thread, and there may be only one for tasks.
    DispatchQueue.global().async {
        gate.prepare {
            isInside.withLock { $0 = true }
            mayLeave.wait()
        }
    }
    try await eventually { isInside.withLock { $0 } }
    #expect(throws: LookBusy.self) { try gate.encode {} }
    mayLeave.signal()
    gate.wait {}
    try gate.encode {}
}

@Test func aThirdFrameHasToWait() throws {
    let frames = FilmEngineFrames(forgetAfter: .milliseconds(200))
    let first = try #require(frames.start())
    #expect(frames.start() != nil)
    #expect(frames.start() == nil)
    frames.finish(first)
    #expect(frames.start() != nil)
    // These two never finish, like command buffers that nobody commits.
    frames.wait()
    #expect(frames.start() != nil)
}

private func shippedLooks() throws -> [Look] {
    let url = try #require(Bundle.main.url(forResource: "looks", withExtension: "json"))
    let catalog = try LookCatalog(data: Data(contentsOf: url))
    #expect(catalog.dropped.isEmpty)
    return catalog.looks
}

@Test func everyLookCanBeShown() async throws {
    let looks = try shippedLooks()
    let film = looks.filter { if case .film = $0.kind { true } else { false } }
    #expect(film.count == 9)
    #expect(film.allSatisfy { FilmEngine.bakedLUT(for: $0) != nil })
    let usable = await FilmEngine.usable(looks)
    #expect(usable.map(\.id) == looks.map(\.id))
    // The LUTs only stand in when there is no engine.
    #expect((usable == looks) == (FilmEngine.version != "none"))
}

@MainActor @Test func filmLooksReachTheStrip() async throws {
    let model = AppModel(environment: .fake())
    try await eventually(60) { model.looks.looks.count == 10 }
    #expect(model.looks.looks.filter { $0.id.hasPrefix("film.") }.count == 9)
}

// MARK: With the engine

#if canImport(FilmEngineC)
@Suite(.serialized, .timeLimit(.minutes(3))) struct FilmEngineTests {
    private let width = 1280, height = 720

    private func look(_ id: String) throws -> Look { try #require(try shippedLooks().first { $0.id == id }) }

    private func finish(_ commands: any MTLCommandBuffer) throws {
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw error }
    }

    private func draw(_ renderer: FilmEngineRenderer, _ pattern: FilmEnginePattern, frame: Int = 0) throws -> FilmEnginePicture {
        let output = try FilmEnginePattern.target(width: pattern.width, height: pattern.height)
        let commands = try #require(GPU.previewQueue.makeCommandBuffer())
        try renderer.encodeLive(commands, luma: pattern.luma, chroma: pattern.chroma, output: output, frameIndex: frame)
        try finish(commands)
        return FilmEnginePicture(output)
    }

    @Test func greyStaysGreyAndBarsEndWhereTheyShould() throws {
        let pattern = try FilmEnginePattern(width: width, height: height)
        let renderer = FilmEngineRenderer(quality: .live)
        try renderer.prepareLive(width: width, height: height, look: look("film.day250.print83").withoutTexture, colour: .appleLog2)
        let picture = try draw(renderer, pattern)
        let ramp = pattern.greyRamp(in: picture)
        #expect(zip(ramp, ramp.dropFirst()).allSatisfy { $0 <= $1 + 0.001 }, "\(ramp)")
        let grey = pattern.middleGrey(in: picture)
        #expect(grey.spread <= 0.03, "\(grey)")
        // The same engine on a software GPU under Linux gave 0.460.
        #expect(abs(grey.green - 0.460) < 0.02, "\(grey)")
        #expect(pattern.worstBarEdge(in: picture) <= 2)

        // The camera's 4:2:2 planes and our own decode of the same picture must look alike.
        let output = try FilmEnginePattern.target(width: width, height: height)
        let commands = try #require(GPU.previewQueue.makeCommandBuffer())
        try renderer.encodeLive(commands, linear: FilmEnginePattern.photo(width: width, height: height), output: output, frameIndex: 0)
        try finish(commands)
        let linear = FilmEnginePicture(output)
        for index in FilmEnginePattern.bars.indices {
            for (a, b) in zip(pattern.bar(index, in: picture).values, pattern.bar(index, in: linear).values) {
                #expect(abs(a - b) < 0.03, "bar \(index)")
            }
        }
    }

    /// For live pictures the app takes the color out itself, for photos the engine does.
    @Test func aMutedLookIsTheSameLiveAndInAPhoto() throws {
        let soft = try look("film.soft100.print83").withoutTexture
        let pattern = try FilmEnginePattern(width: width, height: height)
        let renderer = FilmEngineRenderer(quality: .live)
        try renderer.prepareLive(width: width, height: height, look: soft, colour: .appleLog2)
        let live = try draw(renderer, pattern)
        #expect(pattern.middleGrey(in: live).spread <= 0.03)

        let output = try FilmEnginePattern.target(width: width, height: height)
        try FilmEngineRenderer(quality: .finish).renderStill(input: FilmEnginePattern.photo(width: width, height: height), look: soft,
                                                             rows: 0..<height, output: output, seed: 1)
        let photo = FilmEnginePicture(output)
        for index in FilmEnginePattern.bars.indices {
            for (a, b) in zip(pattern.bar(index, in: live).values, pattern.bar(index, in: photo).values) {
                #expect(abs(a - b) < 0.04, "bar \(index): \(a), \(b)")
            }
        }
    }

    @Test func sameFrameHasTheSameGrain() throws {
        let pattern = try FilmEnginePattern(width: width, height: height)
        let renderer = FilmEngineRenderer(quality: .finish)
        try renderer.prepareLive(width: width, height: height, look: look("film.mono400"), colour: .appleLog2)
        let row = { (picture: FilmEnginePicture) in (0..<200).map { picture[$0, 600].green } }
        let first = row(try draw(renderer, pattern, frame: 5)), other = row(try draw(renderer, pattern, frame: 6))
        #expect(first != other)
        #expect(row(try draw(renderer, pattern, frame: 5)) == first)
    }

    @Test(arguments: [1.0, -1.0]) func printLightBrightensEveryKindOfLook(stops: Double) throws {
        let photo = try FilmEnginePattern.photo(width: 384, height: 288)
        let renderer = FilmEngineRenderer(quality: .finish)
        for id in ["film.day250.print83", "film.slide50", "film.mono400"] {
            var look = try look(id).withoutTexture
            let output = try FilmEnginePattern.target(width: 384, height: 288)
            try renderer.renderStill(input: photo, look: look, rows: 0..<288, output: output, seed: 1)
            let before = FilmEnginePicture(output)[192, 240].green
            guard case .film(var film) = look.kind else { return }
            film.printEV = stops
            look.kind = .film(film)
            try renderer.renderStill(input: photo, look: look, rows: 0..<288, output: output, seed: 1)
            let after = FilmEnginePicture(output)[192, 240].green
            #expect((after - before) * stops > 0.05, "\(id): \(before) to \(after)")
        }
    }

    @Test func stripsMakeTheSamePhoto() throws {
        let width = 768, height = 576
        let photo = try FilmEnginePattern.photo(width: width, height: height)
        var look = try look("film.glow800.print83")
        guard case .film(var film) = look.kind else { return }
        film.mist = 0.5
        film.vignette = 0.5
        look.kind = .film(film)
        let renderer = FilmEngineRenderer(quality: .finish)
        func render(_ rows: Range<Int>) throws -> FilmEnginePicture {
            let output = try FilmEnginePattern.target(width: width, height: rows.count)
            try renderer.renderStill(input: photo, look: look, rows: rows, output: output, seed: 77)
            return FilmEnginePicture(output)
        }
        let whole = try render(0..<height)
        var worst = 0.0
        for top in stride(from: 0, to: height, by: 200) {
            let rows = top..<min(top + 200, height)
            let strip = try render(rows)
            for y in rows { for x in stride(from: 0, to: width, by: 3) {
                for (a, b) in zip(strip[x, y - top].values, whole[x, y].values) { worst = max(worst, abs(a - b)) }
            } }
        }
        #expect(worst * 1023 <= 1, "\(worst * 1023) codes")
    }

    @Test func pushAndPullCanMoveWhileFramesAreDrawn() async throws {
        let renderer = FilmEngineRenderer(quality: .live)
        let base = try look("film.day250.print83")
        try renderer.prepareLive(width: width, height: height, look: base, colour: .appleLog2)
        let end = ContinuousClock.now + .seconds(5)
        let steps = Mutex(0), problems = Mutex<[String]>([]), isDone = Mutex(false)
        DispatchQueue.global().async {
            while ContinuousClock.now < end {
                guard case .film(var film) = base.kind else { break }
                film.pushPullStops = Double(steps.withLock { $0 } % 9) / 4 - 1
                var look = base
                look.kind = .film(film)
                do {
                    try renderer.prepareLive(width: 1280, height: 720, look: look, colour: .appleLog2)
                    steps.withLock { $0 += 1 }
                } catch { problems.withLock { $0.append("\(error)") } }
                Thread.sleep(forTimeInterval: 0.25)
            }
            isDone.withLock { $0 = true }
        }
        let pattern = try FilmEnginePattern(width: width, height: height)
        var drawn = 0, busy = 0
        while ContinuousClock.now < end {
            do {
                _ = try draw(renderer, pattern, frame: drawn)
                drawn += 1
            } catch is LookBusy {
                busy += 1
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        while !isDone.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(problems.withLock { $0 } == [])
        #expect(steps.withLock { $0 } > 3)
        #expect(drawn > 5, "\(drawn) drawn, \(busy) busy")
        #expect(!renderer.isBroken)
    }

    @Test func wrongInputIsRefusedAndBreaksNothing() throws {
        let renderer = FilmEngineRenderer(quality: .live)
        let pattern = try FilmEnginePattern(width: width, height: height)
        #expect(throws: FilmEngineError.notPrepared) { _ = try draw(renderer, pattern) }
        try renderer.prepareLive(width: width, height: height, look: look("film.slide64"), colour: .untagged)
        for _ in 0..<4 { #expect(throws: FilmEngineError.needsLinearInput) { _ = try draw(renderer, pattern) } }
        #expect(!renderer.isBroken)
        try renderer.prepareLive(width: width, height: height, look: look("film.slide64"), colour: .appleLog2)
        _ = try draw(renderer, pattern)
    }

    @Test func probeMeasuresEverything() async throws {
        let result = try await FilmEngineProbe.run(looks: shippedLooks(), frames: 4, stillWidth: 1024, stillHeight: 768)
        #expect(result.speeds.count == 6)
        #expect(result.greyRampRises)
        #expect(result.worstBarEdge <= 2)
        #expect(result.stillMilliseconds > 0)
        print("film engine probe:", String(decoding: try JSONEncoder().encode(result), as: UTF8.self))
    }
}
#else
/// Fails when the app has the engine and these tests can't see it.
@Test func thereIsNoEngineToTest() { #expect(FilmEngine.version == "none") }
#endif
