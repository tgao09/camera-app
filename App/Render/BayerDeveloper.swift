import CamCore
import CoreVideo
import Foundation
import Metal
import os

enum BayerError: LocalizedError, Equatable {
    case notBayer
    case badSize(width: Int, height: Int)
    case badOutput
    case noMemory
    case metal(String)

    var errorDescription: String? {
        switch self {
        case .notBayer: "This frame isn't packed 12-bit RAW."
        case .badSize(let width, let height): "A RAW frame of \(width) x \(height) can't be developed."
        case .badOutput: "The developed picture needs 10-bit 4:2:2 or 4:2:0 at full or half the width and height."
        case .noMemory: "There is no memory left for developing RAW."
        case .metal(let reason): "The GPU can't develop RAW: \(reason)"
        }
    }
}

/// Turns packed 12-bit Bayer frames into Apple Log 2 planes on the GPU. Call it from any one queue at a time.
/// `@unchecked Sendable`: the variables are guarded by `lock`, everything else never changes.
final class BayerDeveloper: @unchecked Sendable {
    /// 'btp2', eight 12-bit samples in 12 bytes.
    static let rawFormat = kCVPixelFormatType_96VersatileBayerPacked12

    private struct Variant: Hashable {
        var isQuarter: Bool
        var halvesRows: Bool
        var isMIPI: Bool
    }

    /// Everything the GPU reads or writes, kept until the command buffer completes.
    /// `@unchecked Sendable`: nobody changes it, the completion handler only lets go of it.
    private struct Held: @unchecked Sendable {
        let raw: CVPixelBuffer
        let output: CVPixelBuffer
        let planes: [CVMetalTexture]
        let input: any MTLBuffer
        let isCopy: Bool
    }

    private let device: any MTLDevice
    private let library: any MTLLibrary
    private let textures: CVMetalTextureCache
    private let logger = Logger(subsystem: "app.procam.camera", category: "bayer")
    private let lock = NSLock()
    private var pipelines: [Variant: any MTLComputePipelineState] = [:]
    private var spareCopies: [any MTLBuffer] = []
    private var lastPathWasCopy: Bool?

    /// True when Metal refused to read the last frame's memory in place. The bench reports it.
    var copiesInput: Bool { lock.withLock { lastPathWasCopy ?? false } }

    init(device: any MTLDevice = GPU.device) throws {
        guard let library = device.makeDefaultLibrary() else { throw BayerError.metal("no shaders in the app") }
        let usage = MTLTextureUsage([.shaderRead, .shaderWrite]).rawValue
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device,
                                  [kCVMetalTextureUsage: usage] as CFDictionary, &cache)
        guard let cache else { throw BayerError.metal("no texture cache") }
        self.device = device
        self.library = library
        textures = cache
    }

    /// Compiles the shaders for one kind of output, so that the first frame doesn't wait for them.
    func prepare(codec: VideoCodec, isQuarter: Bool = false) throws {
        for isMIPI in [false, true] {
            _ = try pipeline(Variant(isQuarter: isQuarter, halvesRows: codec == .hevc10, isMIPI: isMIPI))
        }
    }

    /// Encodes one frame. The size of `output` picks the mode: as large as `raw` for the full develop, or half its
    /// width and height for the quick one without demosaic. Its pixel format picks 4:2:2 or 4:2:0.
    /// Commit `commandBuffer` even if you no longer want the frame, because its completion releases `raw`.
    func encode(commandBuffer: any MTLCommandBuffer, raw: CVPixelBuffer, parameters: BayerParameters,
                into output: CVPixelBuffer) throws {
        let width = CVPixelBufferGetWidth(raw), height = CVPixelBufferGetHeight(raw)
        guard CVPixelBufferGetPixelFormatType(raw) == Self.rawFormat else { throw BayerError.notBayer }
        guard width >= 8, height >= 4, width % 8 == 0, height % 2 == 0 else {
            throw BayerError.badSize(width: width, height: height)
        }
        let variant = try variant(for: output, rawWidth: width, rawHeight: height, isMIPI: parameters.packing == .mipi)
        let pipeline = try pipeline(variant)
        let luma = try plane(0, of: output, format: .r16Unorm)
        let chroma = try plane(1, of: output, format: .rg16Unorm)

        guard CVPixelBufferLockBaseAddress(raw, .readOnly) == kCVReturnSuccess else { throw BayerError.noMemory }
        var isHandedOver = false
        defer { if !isHandedOver { CVPixelBufferUnlockBaseAddress(raw, .readOnly) } }
        let input = try readable(raw, width: width, height: height)

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            if input.isCopy { recycle(input.buffer) }
            throw BayerError.metal("no encoder")
        }
        var uniforms = BayerUniforms(parameters, width: width, height: height, bytesPerRow: input.bytesPerRow)
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(input.buffer, offset: input.offset, index: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<BayerUniforms>.stride, index: 1)
        encoder.setTexture(luma.texture, index: 0)
        encoder.setTexture(chroma.texture, index: 1)
        // Whole threadgroups, because the Simulator may lack uneven ones. The shader leaves out what lies outside.
        let columns = width / 8, rows = height / (variant.isQuarter ? 4 : 2)
        let size = MTLSize(width: pipeline.threadExecutionWidth,
                           height: max(1, min(8, pipeline.maxTotalThreadsPerThreadgroup / pipeline.threadExecutionWidth)),
                           depth: 1)
        encoder.dispatchThreadgroups(MTLSize(width: (columns + size.width - 1) / size.width,
                                             height: (rows + size.height - 1) / size.height, depth: 1),
                                     threadsPerThreadgroup: size)
        encoder.endEncoding()
        Self.tagAsLog2(output)

        let held = Held(raw: raw, output: output, planes: [luma.reference, chroma.reference],
                        input: input.buffer, isCopy: input.isCopy)
        isHandedOver = true
        commandBuffer.addCompletedHandler { [weak self] _ in
            CVPixelBufferUnlockBaseAddress(held.raw, .readOnly)
            if held.isCopy { self?.recycle(held.input) }
        }
    }

    /// The two attachments that make a frame Apple Log 2. Primaries and transfer function stay out on purpose.
    static func tagAsLog2(_ buffer: CVPixelBuffer) {
        CVBufferSetAttachment(buffer, kCVImageBufferLogTransferFunctionKey,
                              kCVImageBufferLogTransferFunction_AppleLog2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey,
                              kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
    }

    // MARK: Pieces

    private func variant(for output: CVPixelBuffer, rawWidth: Int, rawHeight: Int, isMIPI: Bool) throws -> Variant {
        let halvesRows: Bool
        switch CVPixelBufferGetPixelFormatType(output) {
        case kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange: halvesRows = false
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange: halvesRows = true
        default: throw BayerError.badOutput
        }
        let width = CVPixelBufferGetWidth(output), height = CVPixelBufferGetHeight(output)
        if width == rawWidth, height == rawHeight {
            return Variant(isQuarter: false, halvesRows: halvesRows, isMIPI: isMIPI)
        }
        guard width * 2 == rawWidth, height * 2 == rawHeight, height % 2 == 0 else { throw BayerError.badOutput }
        return Variant(isQuarter: true, halvesRows: halvesRows, isMIPI: isMIPI)
    }

    private func pipeline(_ variant: Variant) throws -> any MTLComputePipelineState {
        if let made = lock.withLock({ pipelines[variant] }) { return made }
        let constants = MTLFunctionConstantValues()
        var halvesRows = variant.halvesRows, isMIPI = variant.isMIPI
        constants.setConstantValue(&halvesRows, type: .bool, index: 0)
        constants.setConstantValue(&isMIPI, type: .bool, index: 1)
        let name = variant.isQuarter ? "bayerDevelopQuarter" : "bayerDevelop"
        let made: any MTLComputePipelineState
        do {
            made = try device.makeComputePipelineState(
                function: library.makeFunction(name: name, constantValues: constants))
        } catch {
            throw BayerError.metal(error.localizedDescription)
        }
        lock.withLock { pipelines[variant] = made }
        return made
    }

    private func plane(_ index: Int, of buffer: CVPixelBuffer, format: MTLPixelFormat) throws
        -> (reference: CVMetalTexture, texture: any MTLTexture) {
        var made: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textures, buffer, nil, format,
                                                  CVPixelBufferGetWidthOfPlane(buffer, index),
                                                  CVPixelBufferGetHeightOfPlane(buffer, index), index, &made)
        guard let made, let texture = CVMetalTextureGetTexture(made) else {
            throw BayerError.metal("can't write into plane \(index)")
        }
        return (made, texture)
    }

    private struct Input {
        var buffer: any MTLBuffer
        var offset: Int
        var bytesPerRow: Int
        var isCopy: Bool
    }

    /// `raw` is locked. Metal reads its memory in place if it can, else a copy.
    private func readable(_ raw: CVPixelBuffer, width: Int, height: Int) throws -> Input {
        guard let base = CVPixelBufferGetBaseAddress(raw) else { throw BayerError.noMemory }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(raw)
        // Metal wants whole memory pages, so start at the page the frame begins in.
        let page = UInt(getpagesize())
        let address = UInt(bitPattern: base)
        let start = address / page * page
        let end = (address + UInt(bytesPerRow * height) + page - 1) / page * page
        let offset = Int(address - start)
        if offset % 4 == 0, bytesPerRow % 4 == 0, let pages = UnsafeMutableRawPointer(bitPattern: start),
           let buffer = device.makeBuffer(bytesNoCopy: pages, length: Int(end - start), options: .storageModeShared,
                                          deallocator: nil) {
            note(isCopy: false)
            return Input(buffer: buffer, offset: offset, bytesPerRow: bytesPerRow, isCopy: false)
        }
        let packedRow = width / 8 * 12
        let copy = try spareCopy(length: packedRow * height)
        for row in 0..<height {
            memcpy(copy.contents() + row * packedRow, base + row * bytesPerRow, packedRow)
        }
        note(isCopy: true)
        return Input(buffer: copy, offset: 0, bytesPerRow: packedRow, isCopy: true)
    }

    private func spareCopy(length: Int) throws -> any MTLBuffer {
        let spare: (any MTLBuffer)? = lock.withLock {
            spareCopies.firstIndex { $0.length >= length }.map { spareCopies.remove(at: $0) }
        }
        if let spare { return spare }
        guard let made = device.makeBuffer(length: length, options: .storageModeShared) else { throw BayerError.noMemory }
        return made
    }

    private func recycle(_ copy: any MTLBuffer) {
        lock.withLock { if spareCopies.count < 3 { spareCopies.append(copy) } }
    }

    private func note(isCopy: Bool) {
        let changed = lock.withLock {
            defer { lastPathWasCopy = isCopy }
            return lastPathWasCopy != isCopy
        }
        guard changed else { return }
        logger.notice("RAW frames reach the GPU \(isCopy ? "through a copy" : "in place", privacy: .public)")
    }
}

/// The same layout as in Bayer.metal.
struct BayerUniforms {
    var toRed: SIMD4<Float>
    var toGreen: SIMD4<Float>
    var toBlue: SIMD4<Float>
    var gains: SIMD4<Float>
    var black: Float
    var width: UInt32
    var height: UInt32
    var wordsPerRow: UInt32
    var red: SIMD2<UInt32>
    var padding = SIMD2<UInt32>(0, 0)

    init(_ parameters: BayerParameters, width: Int, height: Int, bytesPerRow: Int) {
        let m = parameters.cameraToAWG.rows.map { Float($0 * parameters.exposure) }
        toRed = SIMD4(m[0], m[1], m[2], 0)
        toGreen = SIMD4(m[3], m[4], m[5], 0)
        toBlue = SIMD4(m[6], m[7], m[8], 0)
        let range = parameters.white - parameters.black
        gains = SIMD4(Float(parameters.redGain / range), Float(parameters.greenGain / range),
                      Float(parameters.blueGain / range), 0)
        black = Float(parameters.black)
        self.width = UInt32(width)
        self.height = UInt32(height)
        wordsPerRow = UInt32(bytesPerRow / 4)
        let pattern = parameters.pattern
        red = SIMD2(pattern == .grbg || pattern == .bggr ? 1 : 0, pattern == .gbrg || pattern == .bggr ? 1 : 0)
    }
}

/// Buffers to develop into, 10-bit video range. ProRes takes 4:2:2, HEVC takes 4:2:0.
/// `@unchecked Sendable`: a `CVPixelBufferPool` may be used from any queue.
final class BayerOutputPool: @unchecked Sendable {
    let width: Int
    let height: Int
    private let pool: CVPixelBufferPool

    init(width: Int, height: Int, codec: VideoCodec) throws {
        let format = codec == .hevc10 ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: format,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [String: String](),
        ]
        var made: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &made)
        guard let made else { throw BayerError.noMemory }
        self.width = width
        self.height = height
        pool = made
    }

    func next() throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &made)
        guard let made else { throw BayerError.noMemory }
        return made
    }
}
