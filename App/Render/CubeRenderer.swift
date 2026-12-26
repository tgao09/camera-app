import CamCore
import Foundation
import Metal
import simd

enum CubeError: LocalizedError, Equatable {
    case notACube
    case badSize
    case metal(String)

    var errorDescription: String? {
        switch self {
        case .notACube: "This look isn't a LUT."
        case .badSize: "The strip doesn't fit the photo."
        case .metal(let reason): "The GPU can't use the LUT: \(reason)"
        }
    }
}

/// Shows the picture through a `.cube` file. It keeps no frames, so one instance can serve several callers,
/// but only one of them may use `prepareLive` and `encodeLive`. Finished copies make their own instance.
/// `output` needs the usage `.shaderWrite`.
/// `@unchecked Sendable`: the variables are guarded by `lock`, everything else never changes.
final class CubeRenderer: LookRendering, @unchecked Sendable {
    /// One LUT on the GPU.
    private struct Table {
        let file: String
        let texture: any MTLTexture
        let size: Int
        let domainMin: SIMD3<Double>
        let domainMax: SIMD3<Double>
    }

    private struct Live {
        let table: Table
        let uniforms: CubeUniforms
        let pipeline: any MTLComputePipelineState
        let linearUniforms: CubeUniforms        // the same LUT for pictures that are linear already
        let linearPipeline: any MTLComputePipelineState
    }

    /// Only its primaries are used, because the picture is linear already.
    static let linearRec2020 = FrameColour(transfer: .sRGB, primaries: .rec2020, matrix: .bt2020,
                                                   isFullRange: true, bitDepth: 10)
    private static let keptTables = 4       // 2 MB each at the largest size

    private let files: LUTFiles
    private let photoEffects = LiveLookPhoto()
    private let lock = NSLock()
    private var tables: [Table] = []        // the newest last
    private var pipelines: [String: any MTLComputePipelineState] = [:]
    private var live: Live?

    init(files: LUTFiles) { self.files = files }

    // MARK: LookRendering

    /// The size doesn't matter here: every frame brings its own output.
    func prepareLive(width: Int, height: Int, look: Look, colour: FrameColour) throws {
        let (table, input) = try table(for: look)
        func uniforms(_ colour: FrameColour) -> CubeUniforms {
            CubeUniforms(colour: colour, input: input, strength: look.strength, size: table.size,
                         domainMin: table.domainMin, domainMax: table.domainMax)
        }
        let made = Live(table: table, uniforms: uniforms(colour), pipeline: try pipeline("cubeLive"),
                        linearUniforms: uniforms(Self.linearRec2020), linearPipeline: try pipeline("cubeStill"))
        lock.withLock { live = made }
    }

    func encodeLive(_ commandBuffer: any MTLCommandBuffer, luma: any MTLTexture, chroma: any MTLTexture,
                    output: any MTLTexture, frameIndex: Int) throws {
        guard let live = lock.withLock({ live }) else { throw LookBusy() }
        try encode(live.pipeline, live.uniforms, table: live.table, luma: luma, chroma: chroma, output: output,
                   into: commandBuffer)
    }

    /// For a frame that got mist, halation or a vignette first. `linear` is .rgba16Float, linear Rec.2020, and exactly
    /// as big as `output`.
    func encodeLive(_ commandBuffer: any MTLCommandBuffer, linear: any MTLTexture, output: any MTLTexture) throws {
        guard let live = lock.withLock({ live }) else { throw LookBusy() }
        guard linear.width == output.width, linear.height == output.height else { throw CubeError.badSize }
        try encode(live.linearPipeline, live.linearUniforms, table: live.table, luma: linear, chroma: nil, output: output,
                   into: commandBuffer)
    }

    func renderStill(input: any MTLTexture, look: Look, rows: Range<Int>, output: any MTLTexture, seed: UInt32) throws {
        try renderStill(input: input, look: look, rows: rows, output: output, seed: seed, focalLength35: 24)
    }

    /// With the look's `effects`. The focal length decides how dark the vignette makes the corners.
    func renderStill(input: any MTLTexture, look: Look, rows: Range<Int>, output: any MTLTexture, seed: UInt32,
                     focalLength35: Double) throws {
        guard rows.lowerBound >= 0, rows.upperBound <= input.height, !rows.isEmpty,
              output.width == input.width, output.height == rows.count else { throw CubeError.badSize }
        let (table, kind) = try table(for: look)
        var uniforms = CubeUniforms(colour: Self.linearRec2020, input: kind, strength: look.strength, size: table.size,
                                    domainMin: table.domainMin, domainMax: table.domainMax)
        uniforms.firstRow = UInt32(rows.lowerBound)
        guard let commandBuffer = GPU.workQueue.makeCommandBuffer() else { throw CubeError.metal("no command buffer") }
        if let effects = look.effects, effects != LookEffects() {
            try photoEffects.encode(commandBuffer, input: input, table: table.texture, cube: uniforms, effects: effects,
                                    focalLength35: focalLength35, rows: rows, output: output, seed: seed)
        } else {
            try encode(pipeline("cubeStill"), uniforms, table: table, luma: input, chroma: nil, output: output,
                       into: commandBuffer)
        }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        if let error = commandBuffer.error { throw CubeError.metal(error.localizedDescription) }
    }

    // MARK: Pieces

    /// Throws only before anything is in the command buffer.
    private func encode(_ pipeline: any MTLComputePipelineState, _ uniforms: CubeUniforms, table: Table,
                        luma: any MTLTexture, chroma: (any MTLTexture)?, output: any MTLTexture,
                        into commandBuffer: any MTLCommandBuffer) throws {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { throw CubeError.metal("no encoder") }
        var uniforms = uniforms
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(&uniforms, length: MemoryLayout<CubeUniforms>.stride, index: 0)
        encoder.setTexture(luma, index: 0)
        if let chroma { encoder.setTexture(chroma, index: 1) }
        encoder.setTexture(table.texture, index: 2)
        encoder.setTexture(output, index: 3)
        // Whole threadgroups, because the Simulator may lack uneven ones. The shader leaves out what lies outside.
        let width = pipeline.threadExecutionWidth
        let height = max(1, min(8, pipeline.maxTotalThreadsPerThreadgroup / width))
        encoder.dispatchThreadgroups(MTLSize(width: (output.width + width - 1) / width,
                                             height: (output.height + height - 1) / height, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
        encoder.endEncoding()
    }

    private func pipeline(_ name: String) throws -> any MTLComputePipelineState {
        if let known = lock.withLock({ pipelines[name] }) { return known }
        let made: any MTLComputePipelineState
        do {
            let library = try GPU.device.makeDefaultLibrary(bundle: .main)
            guard let function = library.makeFunction(name: name) else { throw CubeError.metal("\(name) is missing") }
            made = try GPU.device.makeComputePipelineState(function: function)
        } catch let error as CubeError {
            throw error
        } catch {
            throw CubeError.metal(error.localizedDescription)
        }
        lock.withLock { pipelines[name] = made }
        return made
    }

    /// Reading a file takes up to a second or so. Its name stands for its content, so a known one is never read again.
    private func table(for look: Look) throws -> (Table, CubeInput) {
        guard case .cube(let file, let input) = look.kind else { throw CubeError.notACube }
        let known: Table? = lock.withLock {
            guard let index = tables.firstIndex(where: { $0.file == file }) else { return nil }
            let table = tables.remove(at: index)
            tables.append(table)
            return table
        }
        if let known { return (known, input) }
        let cube = try files.cube(file)
        let made = Table(file: file, texture: try Self.texture(cube), size: cube.size,
                         domainMin: cube.domainMin, domainMax: cube.domainMax)
        lock.withLock {
            tables.append(made)
            if tables.count > Self.keptTables { tables.removeFirst() }
        }
        return (made, input)
    }

    private static func texture(_ cube: CubeFile) throws -> any MTLTexture {
        let size = cube.size
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type3D
        descriptor.pixelFormat = .rgba16Float
        descriptor.width = size
        descriptor.height = size
        descriptor.depth = size
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = GPU.device.makeTexture(descriptor: descriptor) else { throw CubeError.metal("no memory") }
        // Red changes fastest, so it runs along x.
        var values: [Float16] = []
        values.reserveCapacity(size * size * size * 4)
        for index in stride(from: 0, to: cube.table.count, by: 3) {
            values.append(Float16(cube.table[index]))
            values.append(Float16(cube.table[index + 1]))
            values.append(Float16(cube.table[index + 2]))
            values.append(1)
        }
        let bytesPerRow = size * 4 * MemoryLayout<Float16>.stride
        values.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.replace(region: MTLRegionMake3D(0, 0, 0, size, size, size), mipmapLevel: 0, slice: 0,
                            withBytes: base, bytesPerRow: bytesPerRow, bytesPerImage: bytesPerRow * size)
        }
        return texture
    }
}

/// Same memory as `CubeUniforms` in Cube.metal.
struct CubeUniforms {
    var decode: FrameDecode
    var p3To709: simd_float3x3
    var rec709ToP3: simd_float3x3
    var domainMin: SIMD3<Float>
    var domainScale: SIMD3<Float>
    var strength: Float
    var input: UInt32
    var size: UInt32
    var firstRow: UInt32 = 0

    init(colour: FrameColour, input: CubeInput, strength: Double, size: Int,
         domainMin: SIMD3<Double>, domainMax: SIMD3<Double>) {
        decode = FrameDecode(colour)
        p3To709 = Self.matrix(CubeLook.p3To709)
        rec709ToP3 = Self.matrix(CubeLook.rec709ToP3)
        self.domainMin = SIMD3<Float>(domainMin)
        let range = domainMax - domainMin
        domainScale = SIMD3(Float(1 / range.x), Float(1 / range.y), Float(1 / range.z))
        self.strength = Float(strength)
        self.input = switch input {
        case .appleLog2: 0
        case .appleLog: 1
        case .rec709: 2
        }
        self.size = UInt32(size)
    }

    /// The columns of a linear function are its answers for the three unit vectors.
    private static func matrix(_ apply: ((Double, Double, Double)) -> (Double, Double, Double)) -> simd_float3x3 {
        func column(_ v: (Double, Double, Double)) -> SIMD3<Float> {
            let answer = apply(v)
            return SIMD3(Float(answer.0), Float(answer.1), Float(answer.2))
        }
        return simd_float3x3(columns: (column((1, 0, 0)), column((0, 1, 0)), column((0, 0, 1))))
    }
}
