import CamCore
import Foundation
import Metal
import QuartzCore

enum LiveLookError: LocalizedError, Equatable {
    case noFilmEngine
    case metal(String)

    var errorDescription: String? {
        switch self {
        case .noFilmEngine: "This film look needs the film engine, which isn’t in this build."
        case .metal(let reason): "The GPU can’t draw the look: \(reason)"
        }
    }
}

/// A renderer that also takes a picture in linear Rec.2020, .rgba16Float and exactly as big as `output`.
protocol LinearLookRendering: LookRendering {
    func encodeLive(_ commandBuffer: any MTLCommandBuffer, linear: any MTLTexture, output: any MTLTexture,
                    frameIndex: Int, recordedWidth: Int?) throws
}

extension CubeRenderer: LinearLookRendering {
    /// A LUT has no grain of its own, so the last two don't matter.
    func encodeLive(_ commandBuffer: any MTLCommandBuffer, linear: any MTLTexture, output: any MTLTexture,
                    frameIndex: Int, recordedWidth: Int?) throws {
        try encodeLive(commandBuffer, linear: linear, output: output)
    }
}

#if canImport(FilmEngineC)
extension FilmEngineRenderer: LinearLookRendering {}
#endif

/// What the pipeline has to know besides the look.
struct LiveLookConditions: Equatable, Sendable {
    var thermal = ThermalLevel.nominal
    /// For the vignette. 48 and 200 mm are crops, and count with their own number.
    var focalLength35 = 24.0
    /// false: film looks use their LUTs, because bench check 14 found the engine too slow.
    var usesEngine = true

    var isHot: Bool {
        switch thermal {
        case .nominal, .fair: false
        case .serious, .critical, .shutdown: true
        }
    }
}

/// Which renderer draws a look, and what the app adds to it.
struct LiveLookPlan: Equatable {
    /// What the renderer gets. A film look is drawn by the engine, a cube look by `CubeRenderer`.
    var look: Look
    /// Without what the engine does itself.
    var effects: LookEffects

    var isFilm: Bool { if case .film = look.kind { true } else { false } }
    var hasGlow: Bool { effects.mist > 0 || effects.halation > 0 }
    var hasStreaks: Bool { effects.anamorphic > 0 }
    var changesLight: Bool { hasGlow || hasStreaks || effects.vignette > 0 || effects.exposureEV != 0 }

    init(_ look: Look, step: LookStep = .full, usesEngine: Bool = true) {
        self.look = look
        switch look.kind {
        case .film(var film):
            effects = LookEffects(mist: film.mist, vignette: film.vignette, anamorphic: film.anamorphic,
                                  flareTint: film.flareTint, flareHue: film.flareHue)
            if step >= .noTexture {
                film.grain = 0
                film.halation = 0
                self.look.kind = .film(film)
            }
            if step == .lut || !usesEngine, let baked = FilmEngine.bakedLUT(for: look) {
                self.look = baked
                effects = baked.effects ?? LookEffects()
            }
        case .cube:
            effects = look.effects ?? LookEffects()
        }
        if step >= .noMist { effects.mist = 0 }
        if step >= .noTexture {
            effects.grain = 0
            effects.halation = 0
        }
    }

    /// The steps that would make this look cheaper.
    static func steps(for look: Look, usesEngine: Bool) -> [LookStep] {
        var steps: [LookStep] = [], last = LiveLookPlan(look, usesEngine: usesEngine)
        for step in LookStep.allCases {
            let plan = LiveLookPlan(look, step: step, usesEngine: usesEngine)
            if plan != last { steps.append(step) }
            last = plan
        }
        return steps
    }
}

/// Draws every live look. It picks the film engine or the LUT renderer, adds mist, halation, vignette and grain, and
/// makes the look simpler while the phone is hot or the GPU is slow. The preview has one, and finished copies make their
/// own with `.finish`, which never simplifies. Its output needs the usages `.renderTarget` and `.shaderWrite`.
/// `@unchecked Sendable`: the variables are guarded by `lock`. `preparing` lets one prepare in at a time.
final class LiveLookPipeline: LookRendering, @unchecked Sendable {
    private struct Request {
        var width: Int
        var height: Int
        var look: Look
        var colour: FrameColour
    }

    /// Everything that a frame needs, ready to use.
    private struct Ready {
        var request: Request
        var step: LookStep
        var plan: LiveLookPlan
        var renderer: any LinearLookRendering
        var passes: LiveLookPasses?         // nil: the renderer draws the frame alone
        var needsLight: Bool                // it gets linear light instead of the frame
        var number: Int                     // so late GPU times aren't blamed on what came after them
    }

    private let cube: any LinearLookRendering
    private let film: (any LinearLookRendering)?
    private let quality: FilmEngine.Quality
    private let clock: @Sendable () -> Double
    private let queue = DispatchQueue(label: "procam.looks.steps", qos: .userInitiated)
    private let preparing = NSLock()

    private let lock = NSLock()
    private var ready: Ready?
    private var governor = LookGovernor()
    private var conditions = LiveLookConditions()
    private var isChanging = false
    private var lastNumber = 0

    /// `film` nil: a build without the engine, where film looks use their LUTs.
    init(cube: any LinearLookRendering, film: (any LookRendering)?, quality: FilmEngine.Quality = .live,
         clock: @escaping @Sendable () -> Double = CACurrentMediaTime) {
        self.cube = cube
        self.film = film as? any LinearLookRendering
        self.quality = quality
        self.clock = clock
    }

    /// How simple the look is right now.
    var step: LookStep { lock.withLock { ready?.step ?? governor.step } }

    /// Any queue. The next frames follow.
    func update(_ conditions: LiveLookConditions) {
        let changesRenderer = lock.withLock {
            let old = self.conditions
            self.conditions = conditions
            return old.usesEngine != conditions.usesEngine && ready != nil
        }
        if changesRenderer { queue.async { self.prepareAgain() } }
    }

    // MARK: LookRendering

    func prepareLive(width: Int, height: Int, look: Look, colour: FrameColour) throws {
        try preparing.withLock {
            let request = Request(width: width, height: height, look: look, colour: colour)
            let step = lock.withLock {
                governor.use(steps(for: look))
                return governor.step
            }
            try prepare(request, step: step)
        }
    }

    func encodeLive(_ commandBuffer: any MTLCommandBuffer, luma: any MTLTexture, chroma: any MTLTexture,
                    output: any MTLTexture, frameIndex: Int) throws {
        let (now, conditions) = lock.withLock { (ready, self.conditions) }
        guard let now else { throw LookBusy() }
        guard now.request.width == output.width, now.request.height == output.height else { throw LookBusy() }

        if let passes = now.passes {
            var uniforms = LiveLookUniforms(colour: now.request.colour, effects: now.plan.effects,
                                            focalLength35: conditions.focalLength35, isFilm: now.plan.isFilm,
                                            width: output.width, frameIndex: frameIndex)
            uniforms.saturation = Float(now.plan.look.film?.tone?.saturation ?? 1)
            let light = now.needsLight
                ? try passes.encodeLight(commandBuffer, luma: luma, chroma: chroma, uniforms: uniforms) : nil
            let target = passes.hasGrain ? passes.scratch(besides: light) : output
            if let light {
                try now.renderer.encodeLive(commandBuffer, linear: light, output: target, frameIndex: frameIndex,
                                            recordedWidth: luma.width)
            } else {
                try now.renderer.encodeLive(commandBuffer, luma: luma, chroma: chroma, output: target, frameIndex: frameIndex)
            }
            if passes.hasGrain {
                try passes.encodeGrain(commandBuffer, input: target, output: output, uniforms: uniforms)
            }
        } else {
            try now.renderer.encodeLive(commandBuffer, luma: luma, chroma: chroma, output: output, frameIndex: frameIndex)
        }
        // Last, because the caller throws the command buffer away after an error.
        if quality == .live { watch(commandBuffer, number: now.number, isHot: conditions.isHot) }
    }

    /// The film engine and `CubeRenderer` do every effect of a photo themselves.
    func renderStill(input: any MTLTexture, look: Look, rows: Range<Int>, output: any MTLTexture, seed: UInt32) throws {
        let plan = LiveLookPlan(look, usesEngine: film != nil)
        try renderer(for: plan).renderStill(input: input, look: plan.look, rows: rows, output: output, seed: seed)
    }

    // MARK: Preparing

    /// Call it with `lock` held.
    private func steps(for look: Look) -> [LookStep] {
        quality == .live ? LiveLookPlan.steps(for: look, usesEngine: conditions.usesEngine && film != nil) : []
    }

    private func renderer(for plan: LiveLookPlan) throws -> any LinearLookRendering {
        guard plan.isFilm else { return cube }
        guard let film else { throw LiveLookError.noFilmEngine }
        return film
    }

    /// Call it with `preparing` held. The old look stays usable until the new one is ready, or for good after an error.
    private func prepare(_ request: Request, step: LookStep) throws {
        let usesEngine = lock.withLock { conditions.usesEngine } && film != nil
        let plan = LiveLookPlan(request.look, step: step, usesEngine: usesEngine)
        let renderer = try renderer(for: plan)
        // The engine reads only the camera's Log 2 planes itself, and can't take color out of them. A LUT reads every frame.
        let needsLight = plan.changesLight || (plan.isFilm && request.colour != .appleLog2) || plan.look.film?.isMuted == true
        let hasGrain = plan.effects.grain > 0
        var passes: LiveLookPasses?
        if needsLight || hasGrain {
            let old = lock.withLock { ready?.passes }
            // A slider that moves mustn't make new textures for every value.
            if let old, old.width == request.width, old.height == request.height, old.hasGlow == plan.hasGlow,
               old.hasGrain == hasGrain, old.hasStreaks == plan.hasStreaks {
                passes = old
            } else {
                passes = try LiveLookPasses(width: request.width, height: request.height, hasGlow: plan.hasGlow,
                                            hasGrain: hasGrain, hasStreaks: plan.hasStreaks)
            }
        }
        try renderer.prepareLive(width: request.width, height: request.height, look: plan.look, colour: request.colour)
        lock.withLock {
            lastNumber += 1
            ready = Ready(request: request, step: step, plan: plan, renderer: renderer, passes: passes,
                          needsLight: needsLight, number: lastNumber)
            governor.forgetTimes()
        }
    }

    // MARK: Heat and time

    private func watch(_ commandBuffer: any MTLCommandBuffer, number: Int, isHot: Bool) {
        commandBuffer.addCompletedHandler { [weak self] done in
            guard let self, done.error == nil else { return }
            let milliseconds = (done.gpuEndTime - done.gpuStartTime) * 1000
            lock.withLock { if self.ready?.number == number { self.governor.add(gpuMilliseconds: milliseconds) } }
        }
        let now = clock()
        let mustChange = lock.withLock {
            guard !isChanging, let ready else { return false }
            governor.update(isHot: isHot, now: now)
            isChanging = governor.step != ready.step
            return isChanging
        }
        if mustChange { queue.async { self.prepareAgain() } }
    }

    /// Changes to the governor's step while the frames go on with what is ready.
    private func prepareAgain() {
        preparing.withLock {
            defer { lock.withLock { isChanging = false } }
            let (old, step) = lock.withLock { () -> (Ready?, LookStep) in
                if let ready { governor.use(steps(for: ready.request.look)) }
                return (ready, governor.step)
            }
            guard let old else { return }
            do {
                try prepare(old.request, step: step)
                if step != old.step {
                    Log.info(.looks, "live look changed step", ["look": old.request.look.id, "from": "\(old.step)", "to": "\(step)"])
                }
            } catch {
                Log.error(.looks, "live look kept its step", ["look": old.request.look.id, "to": "\(step)", "error": "\(error)"])
                let now = clock()
                lock.withLock { governor.refuse(backTo: old.step, now: now) }
            }
        }
    }
}
