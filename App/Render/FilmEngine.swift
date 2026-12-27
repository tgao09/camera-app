import CamCore
import Foundation
import Metal
#if canImport(FilmEngineC)
import FilmEngineC
#endif

/// The way in to the film engine, Vogel. The app also builds without it, and then there are no film looks.
enum FilmEngine {
    enum Quality: Sendable {
        /// For the preview. Uses the engine's fast tables and never waits for a prepare.
        case live
        /// For finished copies and photos. Exact, on the queue for background work.
        case finish
        /// For takes with the look in the file. The fast tables of `live`, but it waits its turn, on the queue for
        /// background work, so that the preview never holds up a take.
        case recording
    }

    #if canImport(FilmEngineC)
    /// The start of the commit that `scripts/build-film-engine.sh` pins.
    static let version = "04abfa62"
    static func makeRenderer(_ quality: Quality) -> (any LookRendering)? { FilmEngineRenderer(quality: quality) }

    /// Compiles the engine's shaders into a file in Caches, so that the first look doesn't stutter.
    /// Works once, however often it is called.
    static func warmUp() { warmUpOnce }
    // On a queue, like everything that waits for the engine: a task would block a thread that all other tasks share.
    private static let warmUpOnce: Void = DispatchQueue.global(qos: .userInitiated).async {
        do { try FilmEngineContext.live().warmUp() } catch {
            Log.error(.looks, "film engine not warmed up", ["error": "\(error)"])
        }
    }

    /// The same for the context that `.recording` uses. Works once, too.
    static func warmUpForTakes() { warmUpForTakesOnce }
    private static let takesQueue = DispatchQueue(label: "film-engine-takes", qos: .userInitiated)
    private static let warmUpForTakesOnce: Void = takesQueue.async {
        do { try FilmEngineContext.work().warmUp(savesShaders: false) } catch {
            Log.error(.looks, "film engine not warmed up for takes", ["error": "\(error)"])
        }
    }

    /// Returns once a warm-up that has begun is over. In the middle of a take, its steps would hold up the frames.
    static func waitForWarmUpForTakes() { takesQueue.sync {} }

    /// Swaps each film look whose film, print or paper isn't in the engine's pack for its baked LUT, and logs it.
    static func usable(_ looks: [Look]) async -> [Look] {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(returning: looks.compactMap(usable)) }
        }
    }

    private static func usable(_ look: Look) -> Look? {
        guard case .film(let film) = look.kind else { return look }
        do {
            let missing = try FilmEngineContext.live().missingParts(of: film)
            guard !missing.isEmpty else { return look }
            Log.error(.looks, "film look not available", ["look": look.id, "missing": missing.joined(separator: ", ")])
        } catch {
            Log.error(.looks, "film look not available", ["look": look.id, "error": "\(error)"])
        }
        return bakedLUT(for: look)
    }
    #else
    static let version = "none"
    static func makeRenderer(_ quality: Quality) -> (any LookRendering)? { nil }
    static func warmUp() {}
    static func warmUpForTakes() {}
    static func waitForWarmUpForTakes() {}
    static func usable(_ looks: [Look]) async -> [Look] {
        looks.compactMap { if case .film = $0.kind { bakedLUT(for: $0) } else { $0 } }
    }
    #endif

    /// The LUT of each film and print that the app's own looks use.
    private static let bakedFiles: [FilmParts: String] = AppLooks.all.reduce(into: [:]) { files, look in
        guard let film = look.film, Bundle.main.url(forResource: look.id, withExtension: "cube") != nil else { return }
        files[FilmParts(film)] = "bundle:\(look.id).cube"
    }

    /// The same film look as a LUT that ships with the app, for `CubeRenderer`: much cheaper, but it ignores
    /// print light and push and pull. The app adds the other sliders. Saved looks have one too, because it is found by the
    /// film and the print. nil for a film that no look of the app uses.
    static func bakedLUT(for look: Look) -> Look? {
        guard let film = look.film, let file = bakedFiles[FilmParts(film)] else { return nil }
        var baked = look
        baked.kind = .cube(file: file, input: .appleLog2)
        baked.effects = LookEffects(exposureEV: film.exposureEV, grain: film.grain, halation: film.halation,
                                    mist: film.mist, vignette: film.vignette, anamorphic: film.anamorphic,
                                    flareTint: film.flareTint, flareHue: film.flareHue)
        return baked
    }
}

/// What a film look is made of, apart from its sliders.
struct FilmParts: Hashable, Sendable {
    var stockID: String
    var printID: String?
    init(_ film: FilmSettings) {
        stockID = film.stockID
        printID = film.printID
    }
}

enum FilmEngineError: LocalizedError, Equatable {
    case notAFilmLook
    case notPrepared
    /// The engine reads only 10-bit Apple Log planes. Decode other frames and call `encodeLive(_:linear:output:frameIndex:)`.
    case needsLinearInput
    case wrongTexture(String)
    case missingFile(String)
    case failed(call: String, status: UInt32, message: String)
    /// Three errors in a row. Preparing again clears it.
    case broken

    var errorDescription: String? {
        switch self {
        case .notAFilmLook, .notPrepared, .needsLinearInput, .wrongTexture:
            "The film look can’t be shown for this picture."
        case .missingFile: "Part of the film engine is missing from the app."
        case .failed: "The film look failed."
        case .broken: "The film look stopped working. You see the normal picture."
        }
    }
}

/// Lets one thread at a time into an engine context, because sessions of one context share caches without a lock.
/// `@unchecked Sendable`: every `var` is only touched while `condition` is locked.
final class FilmEngineGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var isOccupied = false
    private var prepares = 0

    /// For slow work. Live frames are turned away from the moment it starts waiting.
    func prepare<T>(_ work: () throws -> T) rethrows -> T {
        condition.withLock {
            prepares += 1
            condition.broadcast()       // frames that wait give up
            while isOccupied { condition.wait() }
            isOccupied = true
        }
        defer {
            condition.withLock {
                prepares -= 1
                isOccupied = false
                condition.broadcast()
            }
        }
        return try work()
    }

    /// For a live frame. It may wait for another frame, but never for a prepare.
    func encode<T>(_ work: () throws -> T) throws -> T {
        try condition.withLock {
            while isOccupied, prepares == 0 { condition.wait() }
            guard prepares == 0 else { throw LookBusy() }
            isOccupied = true
        }
        defer { leave() }
        return try work()
    }

    /// For everything that has time.
    func wait<T>(_ work: () throws -> T) rethrows -> T {
        condition.withLock {
            while isOccupied { condition.wait() }
            isOccupied = true
        }
        defer { leave() }
        return try work()
    }

    private func leave() {
        condition.withLock {
            isOccupied = false
            condition.broadcast()
        }
    }
}

/// Counts the frames the GPU is still working on.
/// `@unchecked Sendable`: every `var` is only touched while `condition` is locked.
final class FilmEngineFrames: @unchecked Sendable {
    /// One less than the engine's ring of buffers.
    static let limit = 2
    /// A command buffer that was thrown away before it was committed never completes. After this time its frame is
    /// forgotten, or the look would stay busy for good.
    private let forgetAfter: Duration

    private let condition = NSCondition()
    private var started: [Int: ContinuousClock.Instant] = [:]
    private var next = 0

    init(forgetAfter: Duration = .seconds(3)) { self.forgetAfter = forgetAfter }

    /// A number for `finish`, or nil when there are already two.
    func start() -> Int? {
        condition.withLock {
            forgetOld()
            guard started.count < Self.limit else { return nil }
            next += 1
            started[next] = .now
            return next
        }
    }

    func finish(_ number: Int) {
        condition.withLock {
            started[number] = nil
            condition.broadcast()
        }
    }

    /// Returns when at most `count` frames are left, or the rest are too old to count.
    func wait(until count: Int = 0) {
        condition.withLock {
            forgetOld()
            while started.count > count {
                _ = condition.wait(until: Date(timeIntervalSinceNow: 0.1))
                forgetOld()
            }
        }
    }

    private func forgetOld() {
        let oldest = ContinuousClock.now - forgetAfter
        started = started.filter { $0.value > oldest }
    }
}
