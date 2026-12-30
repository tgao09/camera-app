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
    // Mist spreads a part of all light, so the darks beside bright places lift, and a lamp stays as bright as it was.
    Stored(effects: LookEffects(mist: 1), values: [
        (68, 24, 0.0493, 0.0493, 0.0493), (124, 24, 0.2441, 0.2441, 0.2441), (188, 24, 0.8712, 0.8712, 0.8712),
        (128, 96, 0.9864, 0.9864, 0.9864), (116, 96, 0.3560, 0.3560, 0.3560), (110, 96, 0.2963, 0.2963, 0.2963),
        (100, 96, 0.2522, 0.2522, 0.2522), (84, 96, 0.2237, 0.2237, 0.2237), (20, 130, 0.1906, 0.1906, 0.1906),
    ]),
    // Orange beside the lamp, then red, and nothing far away.
    Stored(effects: LookEffects(halation: 1), values: [
        (116, 96, 0.1903, 0.1820, 0.1811), (110, 96, 0.1852, 0.1812, 0.1811), (100, 96, 0.1831, 0.1811, 0.1810),
    ]),
    Stored(effects: LookEffects(halation: 2), values: [
        (124, 24, 0.1730, 0.1725, 0.1724), (116, 96, 0.2852, 0.1869, 0.1825), (110, 96, 0.2511, 0.1841, 0.1820),
        (100, 96, 0.2143, 0.1825, 0.1815), (128, 110, 0.2653, 0.1849, 0.1822), (20, 130, 0.1810, 0.1810, 0.1810),
    ]),
    Stored(effects: LookEffects(vignette: 1), values: [
        (124, 24, 0.1461, 0.1461, 0.1461), (188, 24, 0.7924, 0.7924, 0.7924), (84, 96, 0.1509, 0.1509, 0.1509),
        (20, 130, 0.0740, 0.0740, 0.0740), (0, 143, 0.0556, 0.0556, 0.0556),
    ]),
    Stored(effects: LookEffects(exposureEV: -1, halation: 2, mist: 1, vignette: 1), values: [
        (124, 24, 0.1039, 0.1037, 0.1037), (116, 96, 0.2174, 0.1715, 0.1694), (100, 96, 0.1296, 0.1147, 0.1143),
        (0, 143, 0.0291, 0.0291, 0.0291),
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

// MARK: Photos

/// The same light as in `planes()`, as a photo.
private func photo() throws -> any MTLTexture {
    let colour = FrameColour.appleLog2
    var values: [SIMD4<Float16>] = []
    for y in 0..<height {
        for x in 0..<width {
            let isHighlight = (120..<136).contains(x) && (88..<104).contains(y)
            let code = Double(isHighlight ? 940 : y < 48 ? 64 + x / 8 * 876 / 31 : 492)
            let light = colour.linearRec2020(y: code, cb: 512, cr: 512)
            values.append(SIMD4(Float16(light.0), Float16(light.1), Float16(light.2), 1))
        }
    }
    let photo = try target()
    photo.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: values, bytesPerRow: width * 8)
    return photo
}

/// The photo with a look, drawn in strips.
private func still(_ cube: CubeRenderer, _ photo: any MTLTexture, _ effects: LookEffects, seed: UInt32 = 3,
                   focalLength35: Double = 24, stripRows: Int = height) throws -> [SIMD4<Float16>] {
    try stride(from: 0, to: height, by: stripRows).flatMap { start in
        let rows = start..<min(start + stripRows, height), strip = try target(width, rows.count)
        try cube.renderStill(input: photo, look: lut(effects), rows: rows, output: strip, seed: seed, focalLength35: focalLength35)
        return pixels(strip)
    }
}

private func difference(_ a: [SIMD4<Float16>], _ b: [SIMD4<Float16>]) -> Float16 {
    zip(a, b).reduce(0) { largest, pair in
        let d = pair.0 - pair.1
        return max(largest, abs(d.x), abs(d.y), abs(d.z))
    }
}

@Test(arguments: [LookEffects(exposureEV: -1, halation: 2, mist: 1, vignette: 1), LookEffects(grain: 2),
                  LookEffects(exposureEV: 0.5, grain: 1, halation: 1, mist: 0.5, vignette: 0.5)])
func aPhotoLooksLikeTheLivePicture(effects: LookEffects) throws {
    let cube = realCube(), pipeline = LiveLookPipeline(cube: cube, film: nil)
    try pipeline.prepareLive(width: width, height: height, look: lut(effects), colour: .appleLog2)
    let live = try draw(pipeline, frame: 3)
    let photo = try photo(), whole = try still(cube, photo, effects)
    #expect(difference(whole, live) < 0.01)
    // The strips fit together, also when the last one is shorter.
    #expect(difference(try still(cube, photo, effects, stripRows: 50), whole) < 0.001)
}

@Test func aPhotoUsesItsSeedAndItsLens() throws {
    let cube = realCube(), photo = try photo()
    let first = try still(cube, photo, LookEffects(grain: 1))
    #expect(try still(cube, photo, LookEffects(grain: 1)) == first)
    #expect(try still(cube, photo, LookEffects(grain: 1), seed: 4) != first)
    // A long lens darkens its corners less.
    let wide = try still(cube, photo, LookEffects(vignette: 1))
    let long = try still(cube, photo, LookEffects(vignette: 1), focalLength35: 100)
    #expect(long[width * height - 1].y > wide[width * height - 1].y * 1.5)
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
    // A saved look has the LUT of its film, but a film that no look of the app uses has none.
    var saved = look
    saved.id = "mine.day"
    #expect(FilmEngine.bakedLUT(for: saved)?.kind == baked.kind)
    let unknown = film { $0.stockID = "no such film" }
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
/// One picture of the pattern in the real engine.
private func draw(_ look: Look, _ pattern: FilmEnginePattern, with pipeline: LiveLookPipeline) async throws -> FilmEnginePicture {
    try pipeline.prepareLive(width: pattern.width, height: pattern.height, look: look, colour: .appleLog2)
    let output = try target(pattern.width, pattern.height)
    // The app warms the same engine up in the background, and a frame gives way to that.
    while true {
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
        return FilmEnginePicture(output)
    }
}

/// So little mist can't be seen, but it makes our own decode run instead of the engine's, and both must give the same
/// film picture.
@Test(.timeLimit(.minutes(3))) func theEngineTakesOurLight() async throws {
    let pattern = try FilmEnginePattern(width: 1280, height: 720)
    let pipeline = LiveLookPipeline(cube: realCube(), film: FilmEngine.makeRenderer(.live))
    var pictures: [FilmEnginePicture] = []
    for mist in [0, 0.01] {
        pictures.append(try await draw(film { $0.mist = mist }.withoutTexture, pattern, with: pipeline))
    }
    let grey = pictures.map { pattern.middleGrey(in: $0) }
    #expect(abs(grey[0].green - 0.460) < 0.02 && abs(grey[1].green - grey[0].green) < 0.01, "\(grey)")
    for index in FilmEnginePattern.bars.indices {
        for (a, b) in zip(pattern.bar(index, in: pictures[0]).values, pattern.bar(index, in: pictures[1]).values) {
            #expect(abs(a - b) < 0.03, "bar \(index): \(a), \(b)")
        }
    }
}

/// A muted film gets less color from our decode when it's live, and from the engine in a photo.
@Test(.timeLimit(.minutes(3))) func aMutedFilmIsTheSameLiveAndInAPhoto() async throws {
    let width = 1280, height = 720
    let muted = film {
        $0.stockID = "reala100"
        $0.tone = FilmTone(saturation: 0.5, shadows: 0.35, softness: 3, grainColour: 0.3)
    }.withoutTexture
    let pattern = try FilmEnginePattern(width: width, height: height)
    let live = try await draw(muted, pattern, with: LiveLookPipeline(cube: realCube(), film: FilmEngine.makeRenderer(.live)))
    #expect(pattern.middleGrey(in: live).spread <= 0.03)

    let output = try target(width, height)
    try FilmEngineRenderer(quality: .finish).renderStill(input: FilmEnginePattern.photo(width: width, height: height), look: muted,
                                                         rows: 0..<height, output: output, seed: 1)
    let photo = FilmEnginePicture(output)
    for index in FilmEnginePattern.bars.indices {
        for (a, b) in zip(pattern.bar(index, in: live).values, pattern.bar(index, in: photo).values) {
            #expect(abs(a - b) < 0.04, "bar \(index): \(a), \(b)")
        }
    }
}
#endif
