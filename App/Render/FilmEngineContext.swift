#if canImport(FilmEngineC)
import CamCore
import FilmEngineC
import Foundation
import Metal

/// One engine context. There are two, so that photos and finished copies never hold up the preview.
/// `@unchecked Sendable`: `handle` never changes, and the engine is only called through `gate`.
final class FilmEngineContext: @unchecked Sendable {
    let handle: ff_context_t
    let gate = FilmEngineGate()

    private static let liveResult = Result { try FilmEngineContext(queue: GPU.previewQueue) }
    private static let workResult = Result { try FilmEngineContext(queue: GPU.workQueue) }

    /// Made on first use, which takes a while: never call these on the main thread or for a live frame.
    static func live() throws -> FilmEngineContext { try liveResult.get() }
    static func work() throws -> FilmEngineContext { try workResult.get() }

    private init(queue: any MTLCommandQueue) throws {
        #if targetEnvironment(simulator)
        let shaders = try Self.file("shaders-iphonesimulator")
        #else
        let shaders = try Self.file("shaders-iphoneos")
        #endif
        let pack = try Self.file("full_catalog.ffpack")
        var context: ff_context_t?
        try shaders.withCString { shaders in
            try pack.withCString { pack in
                var description = ff_context_desc_t()
                description.backend = FF_GPU_METAL
                description.compiled_shader_dir = shaders
                description.initial_pack_path = pack
                description.lut_cache_entries = 8
                description.transient_pool_bytes = 48 << 20
                try filmEngineCheck("create context", ff_context_create_metal(
                    &description, filmEnginePointer(GPU.device), filmEnginePointer(queue), &context))
            }
        }
        guard let context else { throw FilmEngineError.failed(call: "create context", status: 0, message: "no context") }
        handle = context
    }

    private static func file(_ name: String) throws -> String {
        let path = Bundle.main.bundleURL.appending(path: "FilmEngine/\(name)").path
        guard FileManager.default.fileExists(atPath: path) else { throw FilmEngineError.missingFile(name) }
        return path
    }

    func warmUp() throws {
        let folder = URL.cachesDirectory.appending(path: "FilmEngine", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The compiled shaders belong to one build of iOS.
        let system = ProcessInfo.processInfo.operatingSystemVersionString.filter { $0.isLetter || $0.isNumber }
        let archive = folder.appending(path: "\(FilmEngine.version)-\(system).metalarchive")
        let start = ContinuousClock.now
        try gate.prepare {
            let isKnown = FileManager.default.fileExists(atPath: archive.path)
            try filmEngineCheck("prewarm", ff_context_prewarm_pipelines(handle, archive.path, 0))
            if !isKnown { try filmEngineCheck("save shaders", ff_context_save_binary_archive(handle, archive.path)) }
        }
        Log.info(.looks, "film engine ready", ["seconds": (ContinuousClock.now - start) / .seconds(1)])
    }

    func missingParts(of film: FilmSettings) throws -> [String] {
        gate.wait {
            var missing: [String] = []
            if ff_pack_has_stock(handle, film.stockID) == 0 { missing.append(film.stockID) }
            if let print = film.printID {
                let isThere = FilmMedium(film) == .paper ? ff_pack_has_paper(handle, print) : ff_pack_has_print(handle, print)
                if isThere == 0 { missing.append(print) }
            }
            return missing
        }
    }
}

/// Call this right after the engine, on the same thread: the engine keeps its last message per thread.
func filmEngineCheck(_ call: String, _ status: ff_status_t) throws {
    guard status != FF_OK else { return }
    let message = ff_last_error_message().map { String(cString: $0) } ?? "no message"
    throw FilmEngineError.failed(call: call, status: UInt32(status.rawValue), message: message)
}

/// The engine borrows Metal objects for the length of a call.
func filmEnginePointer(_ object: AnyObject) -> UnsafeMutableRawPointer {
    Unmanaged.passUnretained(object).toOpaque()
}
#endif
