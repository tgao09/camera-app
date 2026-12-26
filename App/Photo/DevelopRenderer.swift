import CamCore
import CoreVideo
import Foundation
import Metal
import Synchronization
import simd

/// Thrown between two steps when something more important needs the phone. No failure: the photo is developed later.
struct DevelopStopped: Error {}

/// Tells a running develop to end soon. Callable from any queue.
final class DevelopStop: Sendable {
    private let stopped = Mutex(false)
    var isStopped: Bool { stopped.withLock { $0 } }
    func stop() { stopped.withLock { $0 = true } }
    func check() throws { if isStopped { throw DevelopStopped() } }
}

/// Turns the linear photo into the finished 10-bit picture, strip by strip, with a look or in the normal view.
/// Call it from one queue at a time.
final class DevelopRenderer {
    private let cube: CubeRenderer
    private let film: (any LookRendering)?
    private var pipeline: (any MTLComputePipelineState)?

    init(cube: CubeRenderer, film: (any LookRendering)?) {
        self.cube = cube
        self.film = film
    }

    /// `photo` is linear Rec.2020 in .rgba16Float. The result is a Display P3 picture, as large as the photo.
    /// The focal length is for the vignette of a LUT look.
    func picture(from photo: any MTLTexture, look: Look?, seed: UInt32, focalLength35: Double = 24, stop: DevelopStop,
                 stripRows: Int = DevelopPlan.stripRows) throws -> CVPixelBuffer {
        guard let look else { return try picture(photo, stop, stripRows, draw: nil) }
        func throughLUT(_ look: Look) throws -> CVPixelBuffer {
            try picture(photo, stop, stripRows) { [cube] rows, strip in
                try cube.renderStill(input: photo, look: look, rows: rows, output: strip, seed: seed, focalLength35: focalLength35)
            }
        }
        guard case .film = look.kind else { return try throughLUT(look) }
        if let film {
            do {
                return try picture(photo, stop, stripRows) { rows, strip in
                    try film.renderStill(input: photo, look: look, rows: rows, output: strip, seed: seed)
                }
            } catch {
                try stop.check()
                if error is DevelopStopped { throw error }
                Log.error(.photo, "film engine failed, using the look's LUT", ["look": look.id, "error": "\(error)"])
            }
        }
        // Colors as with the engine, and our own grain and halation. Print light and push or pull are lost.
        guard let baked = FilmEngine.bakedLUT(for: look) else { throw DevelopError.noLook }
        return try throughLUT(baked)
    }

    /// `draw` puts the look of some rows into a strip. nil = the normal view.
    private func picture(_ photo: any MTLTexture, _ stop: DevelopStop, _ stripRows: Int,
                         draw: ((Range<Int>, any MTLTexture) throws -> Void)?) throws -> CVPixelBuffer {
        let plan = DevelopPlan(width: photo.width, height: photo.height, stripRows: stripRows)
        let (picture, target) = try Self.makePicture(width: plan.width, height: plan.height)
        var strip: (any MTLTexture)?
        for rows in plan.strips {
            try stop.check()
            try autoreleasepool {
                guard let draw else {
                    try finish(photo, firstSourceRow: rows.lowerBound, rows: rows, isNormalView: true, into: target)
                    return
                }
                if strip?.height != rows.count {
                    strip = nil         // before the next one, so that only one is in memory
                    strip = try Self.makeStrip(width: plan.width, height: rows.count)
                }
                guard let strip else { throw DevelopError.noMemory }
                try draw(rows, strip)
                try finish(strip, firstSourceRow: 0, rows: rows, isNormalView: false, into: target)
            }
        }
        return picture
    }

    /// Returns when the rows are in the picture.
    private func finish(_ source: any MTLTexture, firstSourceRow: Int, rows: Range<Int>, isNormalView: Bool,
                        into picture: any MTLTexture) throws {
        let pipeline = try readyPipeline()
        guard let commandBuffer = GPU.workQueue.makeCommandBuffer(), let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw DevelopError.metal("no command buffer")
        }
        var uniforms = DevelopUniforms(firstSourceRow: UInt32(firstSourceRow), firstRow: UInt32(rows.lowerBound),
                                       rows: UInt32(rows.count), isNormalView: isNormalView ? 1 : 0)
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(&uniforms, length: MemoryLayout<DevelopUniforms>.stride, index: 0)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(picture, index: 1)
        // Whole threadgroups, because the Simulator may lack uneven ones. The shader leaves out what lies outside.
        let width = pipeline.threadExecutionWidth
        let height = max(1, min(8, pipeline.maxTotalThreadsPerThreadgroup / width))
        encoder.dispatchThreadgroups(MTLSize(width: (picture.width + width - 1) / width,
                                             height: (rows.count + height - 1) / height, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        if let error = commandBuffer.error { throw DevelopError.metal(error.localizedDescription) }
    }

    private func readyPipeline() throws -> any MTLComputePipelineState {
        if let pipeline { return pipeline }
        do {
            guard let function = try GPU.device.makeDefaultLibrary(bundle: .main).makeFunction(name: "developFinish") else {
                throw DevelopError.metal("developFinish is missing")
            }
            let made = try GPU.device.makeComputePipelineState(function: function)
            pipeline = made
            return made
        } catch let error as DevelopError {
            throw error
        } catch {
            throw DevelopError.metal(error.localizedDescription)
        }
    }

    private static func makeStrip(width: Int, height: Int) throws -> any MTLTexture {
        let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        // The film engine draws into it, the LUT shader writes into it.
        shape.usage = [.shaderRead, .shaderWrite, .renderTarget]
        shape.storageMode = .private
        guard let texture = GPU.device.makeTexture(descriptor: shape) else { throw DevelopError.noMemory }
        return texture
    }

    /// The finished picture and the same memory as a texture. The texture keeps the memory by itself.
    private static func makePicture(width: Int, height: Int) throws -> (CVPixelBuffer, any MTLTexture) {
        var buffer: CVPixelBuffer?
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
                                           kCVPixelBufferMetalCompatibilityKey: true]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_ARGB2101010LEPacked,
                            attributes as CFDictionary, &buffer)
        guard let buffer, let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { throw DevelopError.noMemory }
        let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgr10a2Unorm, width: width, height: height, mipmapped: false)
        shape.usage = .shaderWrite
        shape.storageMode = .shared
        guard let texture = GPU.device.makeTexture(descriptor: shape, iosurface: surface, plane: 0) else {
            throw DevelopError.metal("no texture for the 10-bit picture")
        }
        return (buffer, texture)
    }
}

/// Same memory as `DevelopUniforms` in Develop.metal.
struct DevelopUniforms {
    // Only the primaries of this color are used, because the photo is linear already.
    private static let rec2020ToP3 = FrameDecode(FrameColour(
        transfer: .sRGB, primaries: .rec2020, matrix: .bt2020, isFullRange: true, bitDepth: 10)).toP3

    var toP3 = DevelopUniforms.rec2020ToP3
    var firstSourceRow: UInt32
    var firstRow: UInt32
    var rows: UInt32
    var isNormalView: UInt32
}
