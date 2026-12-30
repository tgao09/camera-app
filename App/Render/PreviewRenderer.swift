import CamCore
import CoreGraphics
import CoreVideo
import Foundation
import Metal
import QuartzCore
import UIKit

/// Draws the live picture. It never holds up the media queue: a frame that comes too early is left out and counted.
/// `@unchecked Sendable`: the variables under "Any queue" are guarded by `lock`, the ones under "Render queue" are
/// only touched on `renderQueue`.
final class PreviewRenderer: PreviewRendering, @unchecked Sendable {
    static let drawableFormat = MTLPixelFormat.bgr10a2Unorm
    private static let maximumInFlight = 2

    /// One frame with everything that decides how it looks.
    private struct Job {
        var frame: CameraFrame
        var clipISO: Double
        var settings: PreviewSettings
        var renderer: (any LookRendering)?      // the one for `settings.look`
        var isHot: Bool
    }

    private enum Encoded {
        case ready(any MTLCommandBuffer, PreviewTextures)
        case keepLastPicture
        case failed
    }

    // MARK: Any queue

    private let lock = NSLock()
    private var settings = PreviewSettings()
    private var cubeLooks: (any LookRendering)?
    private var filmLooks: (any LookRendering)?
    private var surfaces: [PreviewSurface] = []     // the last one gets the picture
    private var pending: (frame: CameraFrame, clipISO: Double)?
    private var recentISO = RecentISO()
    private var newestClipISO = 0.0
    private var inFlight = 0
    private var counts = PreviewStats()
    private var gpuTimes: [Double] = []             // milliseconds of the last 60 frames
    private var lastFrameSize: CGSize?
    private var isHot = false
    private var leavesOutNext = false
    private var hasLoggedUntagged = false
    /// Only for screenshots in tests. Holding a frame all the time would take a buffer away from the camera.
    private let keepsNewestFrame: Bool
    private var newestFrame: CameraFrame?

    // MARK: Render queue

    /// Drains after every frame. Otherwise drawables stay around, and the layer runs out of them.
    private let renderQueue = DispatchQueue(label: "procam.preview.render", qos: .userInitiated,
                                            autoreleaseFrequency: .workItem)
    private let looks = PreviewLooks()
    private var library: (any MTLLibrary)?
    private var pipelines: [MTLPixelFormat: any MTLRenderPipelineState] = [:]
    private var cache: CVMetalTextureCache?
    private var lookTexture: (any MTLTexture)?          // holds the look of the frame being drawn, nil = normal view
    private var spareLookTexture: (any MTLTexture)?     // the same one, kept while frames have no look
    private var frameIndex = 0
    private var hasReportedSetup = false
    private var hasReportedFrame = false

    init(keepsNewestFrame: Bool = PreviewRenderer.isRunningTests) {
        self.keepsNewestFrame = keepsNewestFrame
        // Compiling takes a while, so it happens before the first frame.
        renderQueue.async { _ = try? self.pipeline(for: Self.drawableFormat) }
    }

    /// A window snapshot leaves out Metal layers, so tests need the picture in another way.
    static let isRunningTests: Bool = {
        #if targetEnvironment(simulator)
        return NSClassFromString("XCTestCase") != nil
        #else
        return false
        #endif
    }()

    // MARK: PreviewRendering

    func consume(_ frame: CameraFrame) {
        guard frame.kind != .bayer12 else { return }    // for the recorder. The preview gets its own small frames
        let size = CGSize(width: CVPixelBufferGetWidth(frame.pixelBuffer),
                          height: CVPixelBufferGetHeight(frame.pixelBuffer))
        var resized: [PreviewSurface] = []
        var logsUntagged = false
        let wakes: Bool = lock.withLock {
            newestClipISO = recentISO.lowest(adding: frame.info)
            if keepsNewestFrame { newestFrame = frame }
            if frame.colour == .untagged, !hasLoggedUntagged {
                hasLoggedUntagged = true
                logsUntagged = true
            }
            if size != lastFrameSize {
                lastFrameSize = size
                resized = surfaces
            }
            guard !surfaces.isEmpty else { return false }
            if isHot {
                // On purpose, so it doesn't count as skipped.
                leavesOutNext.toggle()
                if leavesOutNext { return false }
            }
            if inFlight >= Self.maximumInFlight {
                counts.skipped += 1
                return false
            }
            if pending != nil { counts.skipped += 1 }
            pending = (frame, newestClipISO)
            return true
        }
        if logsUntagged { Log.warning(.preview, "Frames carry no known color tags. Reading them as sRGB with P3 primaries.") }
        for surface in resized { surface.notify(.frameSize(size)) }
        if wakes { renderQueue.async { self.drawPending() } }
    }

    func update(_ settings: PreviewSettings) { lock.withLock { self.settings = settings } }

    func stats() -> PreviewStats { lock.withLock { counts } }

    func setLookRenderers(cube: (any LookRendering)?, film: (any LookRendering)?) {
        lock.withLock {
            cubeLooks = cube
            filmLooks = film
        }
    }

    // MARK: For CameraView

    /// Size of the newest frame in pixels.
    var frameSize: CGSize? { lock.withLock { lastFrameSize } }

    /// Adds the surface, or changes it if its layer is already known. With several, the newest gets the picture.
    func attach(_ surface: PreviewSurface) {
        lock.withLock {
            if let index = surfaces.firstIndex(where: { $0.layer === surface.layer }) {
                surfaces[index] = surface
            } else {
                surfaces.append(surface)
            }
        }
    }

    func detach(_ layer: CAMetalLayer) {
        lock.withLock {
            surfaces.removeAll { $0.layer === layer }
            if surfaces.isEmpty { pending = nil }
        }
    }

    /// From serious on, the preview draws every second frame and the look at half size.
    func setThermal(_ level: ThermalLevel) {
        let hot = switch level {
        case .nominal, .fair: false
        case .serious, .critical, .shutdown: true
        }
        lock.withLock { isHot = hot }
    }

    // MARK: Drawing on the screen

    private func drawPending() {
        let next: (Job, PreviewSurface)? = lock.withLock {
            guard let (frame, clipISO) = pending, let surface = surfaces.last else { return nil }
            pending = nil
            inFlight += 1
            return (job(frame, clipISO: clipISO), surface)
        }
        guard let (job, surface) = next else { return }

        guard case .ready(let commandBuffer, let textures) = encodeLook(job, area: surface.area) else {
            finish(gpuMilliseconds: nil)
            return
        }
        // From here on the buffer is always committed, even with nothing to show. The look renderer may count its
        // frames with a completion handler, and would wait forever for one that never comes.
        var isShown = false
        if let drawable = surface.layer.nextDrawable(),
           encodePicture(job, textures: textures, area: surface.area, target: drawable.texture,
                         commandBuffer: commandBuffer) {
            commandBuffer.present(drawable)
            isShown = true
        }
        commandBuffer.addCompletedHandler { [weak self, isShown] done in
            withExtendedLifetime(textures) {}
            if let error = done.error { Log.error(.preview, "Preview frame failed", ["error": error.localizedDescription]) }
            let isDrawn = isShown && done.error == nil
            self?.finish(gpuMilliseconds: isDrawn ? (done.gpuEndTime - done.gpuStartTime) * 1000 : nil)
        }
        commandBuffer.commit()
    }

    /// Call it with `lock` held.
    private func job(_ frame: CameraFrame, clipISO: Double) -> Job {
        let renderer: (any LookRendering)? = switch settings.look?.kind {
        case .cube: cubeLooks
        case .film: filmLooks
        case nil: nil
        }
        return Job(frame: frame.withDepthOfItsBuffer(), clipISO: clipISO, settings: settings, renderer: renderer, isHot: isHot)
    }

    /// `gpuMilliseconds` nil: the frame never reached the screen.
    private func finish(gpuMilliseconds: Double?) {
        lock.withLock {
            inFlight -= 1
            guard let gpuMilliseconds else {
                counts.skipped += 1
                return
            }
            counts.drawn += 1
            gpuTimes.append(gpuMilliseconds)
            if gpuTimes.count > 60 { gpuTimes.removeFirst() }
            counts.gpuMilliseconds = gpuTimes.reduce(0, +) / Double(gpuTimes.count)
        }
    }

    // MARK: Encoding

    /// Makes the command buffer and draws the look into it, if there is one. Afterwards `lookTexture` holds the look.
    private func encodeLook(_ job: Job, area: PreviewArea) -> Encoded {
        if cache == nil { cache = PreviewTextures.makeCache() }
        guard let cache, let textures = PreviewTextures(job.frame, cache: cache) else {
            if !hasReportedFrame {
                hasReportedFrame = true
                let buffer = job.frame.pixelBuffer
                Log.error(.preview, "Frame can't become a texture",
                          ["pixelFormat": String(CVPixelBufferGetPixelFormatType(buffer), radix: 16),
                           "planes": CVPixelBufferGetPlaneCount(buffer), "bitDepth": job.frame.colour.bitDepth])
                report("The camera sends a picture that the preview can't show.")
            }
            return .failed
        }
        guard let commandBuffer = GPU.previewQueue.makeCommandBuffer() else { return .failed }
        frameIndex += 1
        if frameIndex.isMultiple(of: 60) { CVMetalTextureCacheFlush(cache, 0) }
        guard let look = job.settings.look, let renderer = job.renderer else {
            looks.rest()
            lookTexture = nil
            return .ready(commandBuffer, textures)
        }
        guard let output = makeLookTexture(for: job, area: area) else {
            lookTexture = nil
            return .ready(commandBuffer, textures)
        }
        switch looks.encode(look, with: renderer, colour: job.frame.colour, luma: textures.luma, chroma: textures.chroma,
                            output: output, commandBuffer: commandBuffer, frameIndex: frameIndex,
                            now: CACurrentMediaTime()) {
        case .drawn:
            lookTexture = output
            return .ready(commandBuffer, textures)
        case .keepLastPicture:
            return .keepLastPicture
        case .normalView(let problem):
            if let problem { report(problem) }
            lookTexture = nil
            guard let fresh = GPU.previewQueue.makeCommandBuffer() else { return .failed }
            return .ready(fresh, textures)
        }
    }

    /// As large as the picture on the screen, but never larger than the frame. The GPU works through the frames in
    /// order, so one texture is enough for both that are in flight.
    private func makeLookTexture(for job: Job, area: PreviewArea) -> (any MTLTexture)? {
        let picture = pictureRect(of: job, in: area)
        let divisor = job.isHot ? 2.0 : 1.0
        func even(_ points: CGFloat, _ limit: Int) -> Int {
            max(2, Int(min(points * area.scale, CGFloat(limit)) / divisor) / 2 * 2)
        }
        // The look is drawn as the sensor sees the picture, and turned afterwards.
        let (across, down) = area.turn.isUpright ? (picture.height, picture.width) : (picture.width, picture.height)
        let width = even(across, CVPixelBufferGetWidth(job.frame.pixelBuffer))
        let height = even(down, CVPixelBufferGetHeight(job.frame.pixelBuffer))
        if let spareLookTexture, spareLookTexture.width == width, spareLookTexture.height == height {
            return spareLookTexture
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width,
                                                                  height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
        descriptor.storageMode = .private
        spareLookTexture = GPU.device.makeTexture(descriptor: descriptor)
        return spareLookTexture
    }

    private func pictureRect(of job: Job, in area: PreviewArea) -> CGRect {
        let frame = CGSize(width: CVPixelBufferGetWidth(job.frame.pixelBuffer),
                           height: CVPixelBufferGetHeight(job.frame.pixelBuffer))
        return area.pictureRect(frame: frame)
    }

    private func encodePicture(_ job: Job, textures: PreviewTextures, area: PreviewArea, target: any MTLTexture,
                               commandBuffer: any MTLCommandBuffer) -> Bool {
        let pipeline: any MTLRenderPipelineState
        do {
            pipeline = try self.pipeline(for: target.pixelFormat)
        } catch {
            if !hasReportedSetup {
                hasReportedSetup = true
                report("The preview can't start: \(error.localizedDescription)")
            }
            return false
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }

        var uniforms = PreviewUniforms(frame: job.frame, settings: job.settings, clipISO: job.clipISO,
                                       scale: area.scale, turn: area.turn)
        uniforms.hasLook = lookTexture == nil ? 0 : 1
        let picture = pictureRect(of: job, in: area)
        encoder.setRenderPipelineState(pipeline)
        encoder.setViewport(MTLViewport(originX: picture.minX * area.scale, originY: picture.minY * area.scale,
                                        width: picture.width * area.scale, height: picture.height * area.scale,
                                        znear: 0, zfar: 1))
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<PreviewUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PreviewUniforms>.stride, index: 0)
        encoder.setFragmentTexture(textures.luma, index: 0)
        encoder.setFragmentTexture(textures.chroma, index: 1)
        // Without a look the shader doesn't read it, but Metal wants something there.
        encoder.setFragmentTexture(lookTexture ?? textures.luma, index: 2)
        if !picture.isEmpty { encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }
        encoder.endEncoding()
        return true
    }

    private func pipeline(for format: MTLPixelFormat) throws -> any MTLRenderPipelineState {
        if let known = pipelines[format] { return known }
        let library = try self.library ?? GPU.device.makeDefaultLibrary(bundle: .main)
        self.library = library
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "previewVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "previewFragment")
        descriptor.colorAttachments[0].pixelFormat = format
        let made = try GPU.device.makeRenderPipelineState(descriptor: descriptor)
        pipelines[format] = made
        return made
    }

    private func report(_ problem: String) {
        Log.error(.preview, problem)
        lock.withLock { surfaces.last }?.notify(.problem(problem))
    }

    // MARK: Pictures without a screen

    /// The picture as the screen would show it, in a texture the CPU can read. It goes through the same code.
    /// nil: the look isn't ready and the screen would keep its last picture. Waits for the GPU, so it is for tests.
    func renderOffscreen(_ frame: CameraFrame, area: PreviewArea,
                         format: MTLPixelFormat = PreviewRenderer.drawableFormat) -> (any MTLTexture)? {
        let job = lock.withLock { self.job(frame, clipISO: frame.info.iso) }
        return renderQueue.sync { renderOffscreen(job, area: area, format: format) }
    }

    private func renderOffscreen(_ job: Job, area: PreviewArea, format: MTLPixelFormat) -> (any MTLTexture)? {
        let size = area.pixelSize
        guard size.width >= 1, size.height >= 1 else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: Int(size.width),
                                                                  height: Int(size.height), mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let target = GPU.device.makeTexture(descriptor: descriptor),
              case .ready(let commandBuffer, let textures) = encodeLook(job, area: area) else { return nil }
        let isDrawn = encodePicture(job, textures: textures, area: area, target: target, commandBuffer: commandBuffer)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        withExtendedLifetime(textures) {}
        return isDrawn && commandBuffer.error == nil ? target : nil
    }

    /// The newest frame as an image, for the screenshots in tests.
    func newestPicture(area: PreviewArea) async -> UIImage? {
        await picture { self.newestFrame.map { ($0, area) } }
    }

    /// This frame as the screen shows it, as large as the screen. nil when there is no screen.
    func picture(of frame: CameraFrame) async -> UIImage? {
        await picture { self.surfaces.last.map { (frame, $0.area) } }
    }

    /// `choose` runs with `lock` held.
    private func picture(_ choose: @escaping @Sendable () -> (CameraFrame, PreviewArea)?) async -> UIImage? {
        await withCheckedContinuation { continuation in
            renderQueue.async {
                let next: (Job, PreviewArea)? = self.lock.withLock {
                    choose().map { (self.job($0.0, clipISO: self.newestClipISO), $0.1) }
                }
                let image: UIImage? = next.flatMap { job, area in
                    self.renderOffscreen(job, area: area, format: .bgra8Unorm).flatMap { Self.image(from: $0, scale: area.scale) }
                }
                continuation.resume(returning: image)
            }
        }
    }

    private static func image(from texture: any MTLTexture, scale: CGFloat) -> UIImage? {
        let bytesPerRow = texture.width * 4
        var bytes = Data(count: bytesPerRow * texture.height)
        bytes.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.getBytes(base, bytesPerRow: bytesPerRow,
                             from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        }
        let layout = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.noneSkipFirst.rawValue)
        guard let provider = CGDataProvider(data: bytes as CFData), let space = CGColorSpace(name: CGColorSpace.displayP3),
              let image = CGImage(width: texture.width, height: texture.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: bytesPerRow, space: space, bitmapInfo: layout, provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: image, scale: scale, orientation: .up)
    }
}
