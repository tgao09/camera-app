#if canImport(FilmEngineC)
import CamCore
import FilmEngineC
import Foundation
import Metal
import Synchronization

/// Draws film looks with the engine. Every texture it draws into needs the usage `.renderTarget`.
/// `@unchecked Sendable`: the two sessions are only touched inside the context's gate, the rest is in `state`.
final class FilmEngineRenderer: LookRendering, @unchecked Sendable {
    /// A change to any of these makes the engine prepare again. Everything else only changes its settings.
    private struct Key: Equatable {
        var width: Int
        var height: Int
        var stock: String
        var print: String?
        var pushPull: Float
    }

    private struct State {
        var prepared: Key?
        var film: FilmSettings?
        var colour = FrameColour.appleLog2
        var requests = 0            // to tell the newest prepare from the ones it overtook
        var waiting = 0
        var errorsInARow = 0
        var isBroken = false
    }

    private static let errorLimit = 3

    private let quality: FilmEngine.Quality
    private let frames = FilmEngineFrames()
    private let state = Mutex(State())
    private var stream: ff_session_stream_t?
    private var still: ff_session_still_t?

    init(quality: FilmEngine.Quality) { self.quality = quality }

    deinit {
        // A session exists only if its context does.
        if let stream, let context = try? liveContext() { context.gate.wait { ff_session_stream_destroy(stream) } }
        if let still, let context = try? FilmEngineContext.work() { context.gate.wait { ff_session_still_destroy(still) } }
    }

    var isBroken: Bool { state.withLock { $0.isBroken } }

    private func liveContext() throws -> FilmEngineContext {
        switch quality {
        case .live: try .live()
        case .finish, .recording: try .work()
        }
    }

    // MARK: Moving picture

    func prepareLive(width: Int, height: Int, look: Look, colour: FrameColour) throws {
        guard case .film(let film) = look.kind else { throw FilmEngineError.notAFilmLook }
        let key = Key(width: width, height: height, stock: film.stockID, print: film.printID,
                      pushPull: Float(film.pushPullStops))
        let request: Int? = state.withLock { state in
            state.requests += 1
            if state.prepared == key, state.waiting == 0, !state.isBroken {
                state.film = film
                state.colour = colour
                return nil
            }
            state.waiting += 1
            return state.requests
        }
        guard let request else { return }
        defer { state.withLock { $0.waiting -= 1 } }

        let context = try liveContext()
        try context.gate.prepare {
            // A newer request is waiting right behind this one.
            guard state.withLock({ $0.requests == request }) else { return }
            if state.withLock({ $0.prepared != key || $0.isBroken }) {
                state.withLock { $0.prepared = nil }
                frames.wait()
                if stream == nil {
                    try filmEngineCheck("create stream", ff_session_stream_create(context.handle, &stream))
                }
                var settings = film.stream(width: width, height: height, recordedWidth: width,
                                           realtime: quality != .finish, frameIndex: 0)
                do {
                    try filmEngineCheck("prepare stream", ff_stream_prepare(
                        stream, UInt32(width), UInt32(height), FF_FMT_RGBA16_FLOAT, &settings))
                } catch {
                    Log.error(.looks, "film look not prepared", ["look": look.id, "error": "\(error)"])
                    throw error
                }
            }
            state.withLock { state in
                state.prepared = key
                state.film = film
                state.colour = colour
                state.errorsInARow = 0
                state.isBroken = false
            }
        }
    }

    func encodeLive(_ commandBuffer: any MTLCommandBuffer, luma: any MTLTexture, chroma: any MTLTexture,
                    output: any MTLTexture, frameIndex: Int) throws {
        try encode(commandBuffer, output: output, recordedWidth: luma.width, frameIndex: frameIndex) { settings, target, colour, tone in
            guard var matrix = colour.filmEngineMatrix else { throw FilmEngineError.needsLinearInput }
            if let tone { matrix = tone.lessColour.times(Matrix3(matrix)).rows }
            guard luma.pixelFormat == .r16Unorm, chroma.pixelFormat == .rg16Unorm else {
                throw FilmEngineError.wrongTexture("planes must be r16Unorm and rg16Unorm")
            }
            var input = ff_ycbcr_input_desc_t()
            input.luma = surface(luma, FF_FMT_R16_UNORM)
            input.chroma = surface(chroma, FF_FMT_RG16_UNORM)
            input.mode = 0                          // 10-bit video range, BT.2020 matrix
            input.source_a = 1                      // the Apple Log curve
            input.scene_scale = 1
            input.input_gain = 1
            // Chroma sits on the left one of its two pixels, not between them.
            input.chroma_offset_x = chroma.width < luma.width ? 0.5 / Float(luma.width) : 0
            withUnsafeMutableBytes(of: &input.mat_to_rec2020) { bytes in
                for (index, value) in matrix.enumerated() {
                    bytes.storeBytes(of: Float(value), toByteOffset: index * MemoryLayout<Float>.stride, as: Float.self)
                }
            }
            return ff_stream_encode_metal_ycbcr_command_buffer(
                stream, filmEnginePointer(commandBuffer), &input, &settings, &target, nil)
        }
    }

    /// For frames that aren't 10-bit Apple Log, or that got mist or a vignette first.
    /// `linear` is .rgba16Float, linear Rec.2020, and exactly as big as `output`. The caller has already taken out the
    /// color that `FilmTone` wants gone.
    func encodeLive(_ commandBuffer: any MTLCommandBuffer, linear: any MTLTexture, output: any MTLTexture,
                    frameIndex: Int, recordedWidth: Int? = nil) throws {
        try encode(commandBuffer, output: output, recordedWidth: recordedWidth ?? linear.width, frameIndex: frameIndex) { settings, target, _, _ in
            guard linear.pixelFormat == .rgba16Float, linear.width == output.width, linear.height == output.height else {
                throw FilmEngineError.wrongTexture("linear input must be rgba16Float and as big as the output")
            }
            var input = surface(linear, FF_FMT_RGBA16_FLOAT)
            return ff_stream_encode_metal_command_buffer(
                stream, filmEnginePointer(commandBuffer), &input, &settings, &target, nil)
        }
    }

    private typealias EngineCall = (inout ff_stream_desc_t, inout ff_external_gpu_surface_t, FrameColour, FilmTone?) throws -> ff_status_t

    private func encode(_ commandBuffer: any MTLCommandBuffer, output: any MTLTexture, recordedWidth: Int,
                        frameIndex: Int, _ call: EngineCall) throws {
        try checkOutput(output)
        func work() throws {
            // Read inside the gate, so it belongs to what the engine has prepared.
            let now = state.withLock { $0 }
            guard !now.isBroken else { throw FilmEngineError.broken }
            guard let key = now.prepared, let film = now.film else {
                if now.waiting > 0 { throw LookBusy() }
                throw FilmEngineError.notPrepared
            }
            // The caller changes the size first and prepares after that.
            guard key.width == output.width, key.height == output.height else { throw LookBusy() }
            if quality != .live { frames.wait(until: FilmEngineFrames.limit - 1) }
            guard let frame = frames.start() else { throw LookBusy() }
            var settings = film.stream(width: key.width, height: key.height, recordedWidth: recordedWidth,
                                       realtime: quality != .finish, frameIndex: frameIndex)
            var target = surface(output, FF_FMT_RGBA16_FLOAT)
            do {
                let status = try call(&settings, &target, now.colour, film.tone)
                try filmEngineCheck("encode frame", status)
            } catch {
                frames.finish(frame)
                if case FilmEngineError.failed = error { countError(error) }
                throw error
            }
            commandBuffer.addCompletedHandler { [weak self, frames] done in
                frames.finish(frame)
                if let error = done.error {
                    // iOS stops all drawing when the app leaves the screen. That says nothing about the engine.
                    if (error as? MTLCommandBufferError)?.code != .notPermitted { self?.countError(error) }
                } else { self?.state.withLock { $0.errorsInARow = 0 } }
            }
        }
        // Before anything is prepared the context may not exist yet, and making it takes too long for a frame.
        let now = state.withLock { $0 }
        if now.prepared == nil { throw now.waiting > 0 ? LookBusy() : FilmEngineError.notPrepared as any Error }
        let gate = try liveContext().gate
        switch quality {
        case .live: try gate.encode(work)
        case .finish, .recording: try gate.wait(work)
        }
    }

    private func countError(_ error: any Error) {
        let isBroken = state.withLock { state in
            state.errorsInARow += 1
            state.isBroken = state.errorsInARow >= Self.errorLimit
            return state.isBroken
        }
        Log.error(.looks, isBroken ? "film look broken" : "film look failed", ["error": "\(error)"])
    }

    // MARK: Photos

    func renderStill(input: any MTLTexture, look: Look, rows: Range<Int>, output: any MTLTexture, seed: UInt32) throws {
        guard case .film(let film) = look.kind else { throw FilmEngineError.notAFilmLook }
        try checkOutput(output)
        guard input.pixelFormat == .rgba16Float, !rows.isEmpty, rows.lowerBound >= 0, rows.upperBound <= input.height,
              output.width == input.width, output.height == rows.count else {
            throw FilmEngineError.wrongTexture("the output must be as wide as the photo and as high as the strip")
        }
        let context = try FilmEngineContext.work()
        try context.gate.wait {
            if still == nil {
                try filmEngineCheck("create still", ff_session_still_create(context.handle, 1024, &still))
            }
            var settings = film.still(width: input.width, height: input.height, seed: seed)
            var source = surface(input, FF_FMT_RGBA16_FLOAT)
            var target = surface(output, FF_FMT_RGBA16_FLOAT)
            var strip = ff_roi_rect_t(x: 0, y: UInt32(rows.lowerBound), w: UInt32(input.width), h: UInt32(rows.count))
            // Hash 0 tells the engine not to keep results between calls. With fixed print tone it measures nothing in the
            // picture, so keeping them saves no time, and a reused texture can never show an older photo.
            do {
                try filmEngineCheck("render still", ff_still_render_external(
                    still, &source, 0, &settings, &strip, &target, nil))
            } catch {
                Log.error(.looks, "photo not rendered", ["look": look.id, "rows": "\(rows)", "error": "\(error)"])
                throw error
            }
            // Gives the memory back before the picture is encoded.
            if rows.upperBound == input.height {
                ff_session_still_invalidate_cache(still)
                ff_context_trim_memory(context.handle)
            }
        }
    }

    // MARK: Textures

    private func checkOutput(_ output: any MTLTexture) throws {
        guard output.pixelFormat == .rgba16Float, output.usage.contains(.renderTarget) else {
            throw FilmEngineError.wrongTexture("the output must be rgba16Float with the usage renderTarget")
        }
    }

    private func surface(_ texture: any MTLTexture, _ format: ff_pixel_format_t) -> ff_external_gpu_surface_t {
        ff_external_gpu_surface_t(backend: FF_GPU_METAL, native_texture: filmEnginePointer(texture),
                                  width: UInt32(texture.width), height: UInt32(texture.height),
                                  pixel_format: format, color_space: 0)
    }
}
#endif
