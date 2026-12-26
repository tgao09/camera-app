import CamCore
import Foundation
import Metal
import Synchronization
import Testing
@testable import ProCam

private struct Missing: Error {}

private let width = 256, height = 144

/// A grey ramp in 32 steps on top, middle grey below, and in it one highlight of 16 x 16 pixels at linear 12.
private func planes() throws -> (luma: any MTLTexture, chroma: any MTLTexture) {
    var values: [UInt16] = []
    for y in 0..<height {
        for x in 0..<width {
            let isHighlight = (120..<136).contains(x) && (88..<104).contains(y)
            values.append(UInt16(isHighlight ? 940 : y < 48 ? 64 + x / 8 * 876 / 31 : 492) << 6)
        }
    }
    let luma = try texture(.r16Unorm, width, height), chroma = try texture(.rg16Unorm, width / 2, height / 2)
    luma.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: values, bytesPerRow: width * 2)
    chroma.replace(region: MTLRegionMake2D(0, 0, width / 2, height / 2), mipmapLevel: 0,
                   withBytes: [UInt16](repeating: 512 << 6, count: width * height / 2), bytesPerRow: width * 2)
    return (luma, chroma)
}

private func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int,
                     usage: MTLTextureUsage = .shaderRead) throws -> any MTLTexture {
    let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
    shape.usage = usage
    shape.storageMode = .shared
    guard let made = GPU.device.makeTexture(descriptor: shape) else { throw Missing() }
    return made
}

private func target(_ width: Int = width, _ height: Int = height) throws -> any MTLTexture {
    try texture(.rgba16Float, width, height, usage: [.shaderRead, .shaderWrite, .renderTarget])
}

private func pixels(_ texture: any MTLTexture) -> [SIMD4<Float16>] {
    var values = [SIMD4<Float16>](repeating: .zero, count: texture.width * texture.height)
    texture.getBytes(&values, bytesPerRow: texture.width * 8,
                     from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
    return values
}

private func lut(_ effects: LookEffects?) -> Look {
    Look(id: "cube.neutral709", name: "Neutral", kind: .cube(file: "bundle:neutral709.cube", input: .appleLog2), effects: effects)
}

private func film(_ change: (inout FilmSettings) -> Void = { _ in }) -> Look {
    var film = FilmSettings(stockID: "vision250d", printID: "vision2383")
    change(&film)
    return Look(id: "film.day250.print83", name: "Day 250", kind: .film(film))
}

/// One frame through the pipeline. Returns the finished picture.
@discardableResult
private func draw(_ pipeline: LiveLookPipeline, frame: Int = 0) throws -> [SIMD4<Float16>] {
    let (luma, chroma) = try planes()
    let output = try target()
    let commands = try #require(GPU.previewQueue.makeCommandBuffer())
    try pipeline.encodeLive(commands, luma: luma, chroma: chroma, output: output, frameIndex: frame)
    commands.commit()
    commands.waitUntilCompleted()
    if let error = commands.error { throw error }
    return pixels(output)
}

private func realCube() -> CubeRenderer { CubeRenderer(files: LUTFiles(folders: .temporary())) }

// MARK: The picture

private struct Stored {
    var effects: LookEffects
    /// Linear Display P3 at a few places, from the same shaders run on a CPU under Linux.
    var values: [(x: Int, y: Int, red: Double, green: Double, blue: Double)]
}

private let stored = [
    Stored(effects: LookEffects(), values: [
        (4, 24, 0, 0, 0), (68, 24, 0.0197, 0.0197, 0.0197), (124, 24, 0.1724, 0.1724, 0.1724),
        (188, 24, 0.8715, 0.8715, 0.8715), (252, 24, 0.9864, 0.9864, 0.9864), (116, 96, 0.1810, 0.1810, 0.1810),
    ]),
    // The ramp's bright end glows too, but what is darker than 100% keeps its level.
    Stored(effects: LookEffects(mist: 1), values: [
        (68, 24, 0.0197, 0.0197, 0.0197), (124, 24, 0.1724, 0.1724, 0.1724), (188, 24, 0.8765, 0.8765, 0.8765),
        (128, 96, 0.9844, 0.9844, 0.9844), (116, 96, 0.6600, 0.6600, 0.6600), (110, 96, 0.3313, 0.3313, 0.3313),
        (100, 96, 0.2203, 0.2203, 0.2203), (84, 96, 0.1878, 0.1878, 0.1878), (20, 130, 0.1810, 0.1810, 0.1810),
    ]),
    Stored(effects: LookEffects(halation: 2), values: [
        (124, 24, 0.1724, 0.1724, 0.1724), (116, 96, 0.5990, 0.1603, 0.1815), (110, 96, 0.3058, 0.1747, 0.1811),
        (100, 96, 0.2123, 0.1793, 0.1810), (128, 110, 0.3906, 0.1705, 0.1813), (20, 130, 0.1810, 0.1810, 0.1810),
    ]),
    Stored(effects: LookEffects(vignette: 1), values: [
        (124, 24, 0.1461, 0.1461, 0.1461), (188, 24, 0.7924, 0.7924, 0.7924), (84, 96, 0.1509, 0.1509, 0.1509),
        (20, 130, 0.0740, 0.0740, 0.0740), (0, 143, 0.0556, 0.0556, 0.0556),
    ]),
    Stored(effects: LookEffects(exposureEV: -1, halation: 2, mist: 1, vignette: 1), values: [
        (124, 24, 0.0732, 0.0732, 0.0732), (116, 96, 0.5200, 0.3128, 0.3230), (100, 96, 0.1138, 0.0989, 0.0997),
        (0, 143, 0.0277, 0.0277, 0.0277),
    ]),
]

@Test(arguments: stored.indices) func rampAndHighlightLookAsStored(index: Int) throws {
    let pipeline = LiveLookPipeline(cube: realCube(), film: nil)
    try pipeline.prepareLive(width: width, height: height, look: lut(stored[index].effects), colour: .appleLog2)
    let picture = try draw(pipeline)
    for wanted in stored[index].values {
        let got = picture[wanted.y * width + wanted.x]
        #expect(abs(Double(got.x) - wanted.red) < 0.004 && abs(Double(got.y) - wanted.green) < 0.004
                && abs(Double(got.z) - wanted.blue) < 0.004, "\(wanted): \(got)")
    }
    let ramp = (0..<32).map { picture[8 * width + $0 * 8 + 4].y }
    #expect(zip(ramp, ramp.dropFirst()).allSatisfy { $0 <= $1 + 0.001 } || stored[index].effects.vignette > 0, "\(ramp)")
}

@Test func grainMatchesTheMathsAndMovesWithTheFrame() throws {
    let pipeline = LiveLookPipeline(cube: realCube(), film: nil)
    try pipeline.prepareLive(width: width, height: height, look: lut(nil), colour: .appleLog2)
    let clean = try draw(pipeline)
    try pipeline.prepareLive(width: width, height: height, look: lut(LookEffects(grain: 2)), colour: .appleLog2)
    let grainy = try draw(pipeline, frame: 3)
    #expect(try draw(pipeline, frame: 3) == grainy)
    #expect(try draw(pipeline, frame: 4) != grainy)

    let side = LiveLookPasses.noiseSide, noise = LiveLookMath.blueNoise(side: side)
    let offset = LiveLookMath.grainOffset(frameIndex: 3, side: side)
    func shown(_ linear: Float16) -> Double {
        let v = Double(linear)
        return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
    }
    for (x, y) in [(10, 120), (11, 120), (200, 70), (124, 20), (188, 20), (4, 20)] {
        let value = Double(noise[(y + offset.y) % side * side + (x + offset.x) % side])
        let wanted = LiveLookMath.grain(code: shown(clean[y * width + x].y), noise: value, amount: 2)
        #expect(abs(shown(grainy[y * width + x].y) - wanted) < 0.002, "\(x), \(y)")
    }
}

// MARK: Who draws what

/// Remembers what it was asked for, and draws nothing.
private final class FakeLook: LinearLookRendering {
    struct Broken: Error {}
    private struct State {
        var prepared: [Look] = []
        var calls: [String] = []
        var breaks = false
    }
    private let state = Mutex(State())
    var prepared: [Look] { state.withLock { $0.prepared } }
    var calls: [String] { state.withLock { $0.calls } }
    func setBreaks(_ breaks: Bool) { state.withLock { $0.breaks = breaks } }

    func prepareLive(width: Int, height: Int, look: Look, colour: FrameColour) throws {
        try state.withLock {
            if $0.breaks { throw Broken() }
            $0.prepared.append(look)
        }
    }
    func encodeLive(_ commandBuffer: any MTLCommandBuffer, luma: any MTLTexture, chroma: any MTLTexture,
                    output: any MTLTexture, frameIndex: Int) throws {
        state.withLock { $0.calls.append("planes") }
    }
    func encodeLive(_ commandBuffer: any MTLCommandBuffer, linear: any MTLTexture, output: any MTLTexture,
                    frameIndex: Int, recordedWidth: Int?) throws {
        state.withLock { $0.calls.append("linear \(linear.width)x\(linear.height) of \(recordedWidth ?? 0)") }
    }
    func renderStill(input: any MTLTexture, look: Look, rows: Range<Int>, output: any MTLTexture, seed: UInt32) throws {
        state.withLock { $0.calls.append("still \(look.id)") }
    }
}

@Test func filmGetsTheCamerasPlanesOrOurLight() throws {
    let cube = FakeLook(), engine = FakeLook()
    let pipeline = LiveLookPipeline(cube: cube, film: engine)
    #expect(throws: LookBusy.self) { try draw(pipeline) }
    let looks: [(Look, FrameColour)] = [(film(), .appleLog2), (film { $0.mist = 0.5 }, .appleLog2),
                                        (film { $0.vignette = 0.5 }, .appleLog2), (film(), .untagged)]
    for (look, colour) in looks {
        try pipeline.prepareLive(width: width, height: height, look: look, colour: colour)
        // The engine never reads 8-bit planes, but our decode doesn't mind that these are deeper.
        try draw(pipeline)
    }
    let linear = "linear 256x144 of 256"
    #expect(engine.calls == ["planes", linear, linear, linear])
    #expect(engine.prepared == looks.map(\.0))

    try pipeline.prepareLive(width: width, height: height, look: lut(nil), colour: .untagged)
    try draw(pipeline)
    try pipeline.renderStill(input: target(), look: film(), rows: 0..<height, output: target(), seed: 1)
    try pipeline.renderStill(input: target(), look: lut(nil), rows: 0..<height, output: target(), seed: 1)
    #expect(cube.calls == ["planes", "still cube.neutral709"])
    #expect(engine.calls.last == "still film.day250.print83")
}

@Test func filmUsesItsLUTWithoutTheEngine() async throws {
    let cube = FakeLook(), engine = FakeLook()
    let look = film { $0.vignette = 0.5 }
    let without = LiveLookPipeline(cube: cube, film: nil)
    try without.prepareLive(width: width, height: height, look: look, colour: .appleLog2)
    let baked = try #require(cube.prepared.first)
    #expect(baked == FilmEngine.bakedLUT(for: look))
    #expect(baked.effects == LookEffects(grain: 1, halation: 1, vignette: 0.5))
    var unknown = look
    unknown.id = "film.mine"
    #expect(throws: LiveLookError.noFilmEngine) {
        try without.prepareLive(width: width, height: height, look: unknown, colour: .appleLog2)
    }

    // The bench found the engine too slow.
    let slow = LiveLookPipeline(cube: cube, film: engine)
    try slow.prepareLive(width: width, height: height, look: look, colour: .appleLog2)
    #expect(engine.prepared.count == 1)
    slow.update(LiveLookConditions(usesEngine: false))
    try await eventually { cube.prepared.count == 2 }
    #expect(cube.prepared.last == baked)
}

// MARK: Heat

@Test func aHotPhoneMakesTheLookSimplerAndCalmBringsItBack() async throws {
    let time = Mutex(1000.0)
    let cube = FakeLook(), engine = FakeLook()
    let pipeline = LiveLookPipeline(cube: cube, film: engine, clock: { time.withLock { $0 } })
    let look = film { $0.mist = 0.5 }
    try pipeline.prepareLive(width: width, height: height, look: look, colour: .appleLog2)
    try draw(pipeline)
    #expect(pipeline.step == .full)

    pipeline.update(LiveLookConditions(thermal: .serious))
    /// Draws until the change has happened, because it runs beside the frames.
    func reaches(_ step: LookStep) async throws {
        try await eventually { (try? draw(pipeline)) != nil && pipeline.step == step }
    }
    for step in [LookStep.noMist, .noTexture, .lut] {
        try await reaches(step)
        time.withLock { $0 += 21 }
    }
    let calls = engine.calls.count, before = cube.calls.count
    try draw(pipeline)
    #expect(engine.calls.count == calls)
    #expect(cube.calls.count == before + 1 && cube.calls.allSatisfy { $0 == "planes" })
    #expect(cube.prepared.first?.effects?.grain == 1)       // the plan leaves it out, the look still has it
    guard case .film(let plain) = engine.prepared.last?.kind else { throw Missing() }
    #expect(plain.grain == 0 && plain.halation == 0)

    pipeline.update(LiveLookConditions())
    // The engine fails once, so the LUT stays and the next try waits longer.
    engine.setBreaks(true)
    try draw(pipeline)
    time.withLock { $0 += 61 }
    try draw(pipeline)
    try await Task.sleep(for: .milliseconds(200))
    #expect(pipeline.step == .lut)
    engine.setBreaks(false)
    for (step, wait) in [(LookStep.noTexture, 121.0), (.noMist, 121), (.full, 61)] {
        try draw(pipeline)
        time.withLock { $0 += wait }
        try await reaches(step)
    }
    #expect(engine.prepared.last == look)
}

@Test func finishedCopiesNeverGetSimpler() async throws {
    let engine = FakeLook()
    let pipeline = LiveLookPipeline(cube: FakeLook(), film: engine, quality: .finish)
    pipeline.update(LiveLookConditions(thermal: .critical))
    try pipeline.prepareLive(width: width, height: height, look: film(), colour: .appleLog2)
    for _ in 0..<3 { try draw(pipeline) }
    try await Task.sleep(for: .milliseconds(100))
    #expect(pipeline.step == .full)
    #expect(engine.prepared == [film()])
}

@Test func onlyUsefulStepsAreTaken() {
    #expect(LiveLookPlan.steps(for: film(), usesEngine: true) == [.noTexture, .lut])
    #expect(LiveLookPlan.steps(for: film { $0.mist = 1 }, usesEngine: true) == [.noMist, .noTexture, .lut])
    #expect(LiveLookPlan.steps(for: film(), usesEngine: false) == [.noTexture])
    #expect(LiveLookPlan.steps(for: lut(nil), usesEngine: true) == [])
    #expect(LiveLookPlan.steps(for: lut(LookEffects(grain: 1)), usesEngine: true) == [.noTexture])
    // The exposure slider and the vignette stay when the LUT takes over.
    let last = LiveLookPlan(film { $0.exposureEV = 1; $0.vignette = 0.3 }, step: .lut)
    #expect(!last.isFilm && last.effects == LookEffects(exposureEV: 1, vignette: 0.3))
}

// MARK: In the app

@MainActor @Test func thePipelineIsInBothLookPlacesAndFollowsTheLens() async throws {
    let model = AppModel(environment: .fake())
    let film = try #require(model.environment.filmLooks)
    let cube = try #require(model.environment.cubeLooks)
    #expect(film is LiveLookPipeline && film === cube)
    #expect(model.lookConditions == LiveLookConditions())
    await model.camera.select(.mm100)
    try await eventually { model.lookConditions.focalLength35 == 100 }
    model.settings.usesFilmEngineLive = false
    #expect(!model.lookConditions.usesEngine)
}

#if canImport(FilmEngineC)
/// Mist changes nothing at middle grey and hardly anything in the bars, so there our own decode and the engine's must
/// give the same film picture.
@Test(.timeLimit(.minutes(3))) func theEngineTakesOurLight() async throws {
    let pattern = try FilmEnginePattern(width: 1280, height: 720)
    let pipeline = LiveLookPipeline(cube: realCube(), film: FilmEngine.makeRenderer(.live))
    var pictures: [FilmEnginePicture] = []
    for mist in [0, 1.0] {
        let look = film { $0.mist = mist }.withoutTexture
        try pipeline.prepareLive(width: 1280, height: 720, look: look, colour: .appleLog2)
        let output = try target(1280, 720)
        // The app warms the same engine up in the background, and a frame gives way to that.
        var isDrawn = false
        while !isDrawn {
            let commands = try #require(GPU.previewQueue.makeCommandBuffer())
            do {
                try pipeline.encodeLive(commands, luma: pattern.luma, chroma: pattern.chroma, output: output, frameIndex: 0)
            } catch is LookBusy {
                try await Task.sleep(for: .milliseconds(50))
                continue
            }
            commands.commit()
            await commands.completed()
            if let error = commands.error { throw error }
            isDrawn = true
        }
        pictures.append(FilmEnginePicture(output))
    }
    let grey = pictures.map { pattern.middleGrey(in: $0) }
    #expect(abs(grey[0].green - 0.460) < 0.02 && abs(grey[1].green - grey[0].green) < 0.01, "\(grey)")
    for index in FilmEnginePattern.bars.indices {
        for (a, b) in zip(pattern.bar(index, in: pictures[0]).values, pattern.bar(index, in: pictures[1]).values) {
            #expect(abs(a - b) < 0.03, "bar \(index): \(a), \(b)")
        }
    }
}
#endif
