import CamCore
import CoreImage
import Foundation
import ImageIO
import Metal

enum DevelopError: LocalizedError, Equatable {
    case unreadable
    case noMemory
    case waitsForMemory
    case noLook
    case metal(String)
    case notWritten(String)
    case keepsEndingTheApp

    var errorDescription: String? {
        switch self {
        case .unreadable: "iOS can't develop this RAW file."
        case .noMemory: "There isn't enough memory to develop this photo."
        case .waitsForMemory: "There isn't enough memory right now. The photo is developed when you come back to the app."
        case .noLook: "This look can't be used for photos in this build."
        case .metal(let reason): "The GPU can't develop the photo: \(reason)"
        case .notWritten(let reason): "The finished photo couldn't be saved: \(reason)"
        case .keepsEndingTheApp: "Developing this photo ended the app twice, so it stays RAW only. Pick a look to try again."
        }
    }
}

/// Opens a RAW file as plain linear light, with everything off that makes it look finished.
enum DevelopRAW {
    /// Stops added to each kind of RAW, so that both land at the same brightness. Bench check 13 measures the difference.
    static func offsetEV(_ mode: PhotoMode) -> Double {
        switch mode {
        case .proRAW48, .heif48: 0
        case .bayer12: 0
        }
    }

    /// How far the decoder stretches the highlights for a brighter screen. 0 keeps the light as the file has it, up to the
    /// file's own white. 2, the most there is, made a white wall 1.9 stops too bright, see WP-32 in the spec.
    static let highlightRange: Float = 0

    /// `highlightRange` differs only where the two are compared.
    static func open(_ url: URL, mode: PhotoMode, whiteBalance: TakeSidecar.WhiteBalance?,
                     highlightRange: Float = Self.highlightRange) throws -> CIRAWFilter {
        guard let raw = CIRAWFilter(imageURL: url) else { throw DevelopError.unreadable }
        // First, because it decides what the others can do. RAW 9 costs far more, and Apple knows of wrong colors with it
        // in a working color space of one's own, which is what we use. A fixed version also keeps an update of iOS from
        // changing how a photo looks when it is developed again.
        let versions = raw.supportedDecoderVersions
        if let version = [CIRAWDecoderVersion.version8DNG, .version8].first(where: versions.contains) { raw.decoderVersion = version }
        raw.boostAmount = 0
        raw.boostShadowAmount = 0
        // Not 0 by itself. It would take a little light off everything, which darkens and tints the shadows.
        raw.shadowBias = 0
        if raw.isLocalToneMapSupported { raw.localToneMapAmount = 0 }
        if raw.isContrastSupported { raw.contrastAmount = 0 }
        if raw.isSharpnessSupported { raw.sharpnessAmount = 0 }
        if raw.isDetailSupported { raw.detailAmount = 0 }
        raw.isGamutMappingEnabled = false
        raw.extendedDynamicRangeAmount = highlightRange
        if raw.isHighlightRecoverySupported { raw.isHighlightRecoveryEnabled = true }
        // The default differs from file to file.
        if raw.isLensCorrectionSupported { raw.isLensCorrectionEnabled = true }
        // ProRAW comes with its noise already reduced.
        let isPlain = mode == .bayer12
        if raw.isLuminanceNoiseReductionSupported { raw.luminanceNoiseReductionAmount = isPlain ? 0.1 : 0 }
        if raw.isColorNoiseReductionSupported { raw.colorNoiseReductionAmount = isPlain ? 0.5 : 0 }
        if let whiteBalance, case .manual = whiteBalance.request, whiteBalance.kelvin > 0 {
            raw.neutralTemperature = Float(whiteBalance.kelvin)
            raw.neutralTint = Float(whiteBalance.tint)
        }
        raw.exposure = Float(offsetEV(mode))
        return raw
    }

    /// For the log and the report: how iOS reads this file.
    static func facts(_ raw: CIRAWFilter) -> String {
        "version \(raw.decoderVersion.rawValue), \(Int(raw.nativeSize.width))x\(Int(raw.nativeSize.height)), "
            + "baseline exposure \(raw.baselineExposure), "
            + "lens correction \(raw.isLensCorrectionSupported ? "supported" : "not supported")"
    }

    /// Only what is about light. A DNG can also hold serial numbers and names, which don't belong in a report.
    private static let lightKeys = ["AsShotNeutral", "BaselineExposure", "BaselineExposureOffset", "BlackLevel",
                                    "LinearResponseLimit", "WhiteLevel"]

    /// What the DNG says about its own light, which iOS may present in another way. Neutral light in the file ends at
    /// 2 to the power of its baseline exposure.
    static func fileFacts(_ url: URL) -> String {
        let dng = DevelopFile.properties(of: url)[kCGImagePropertyDNGDictionary as String] as? [String: Any] ?? [:]
        return lightKeys.filter { dng[$0] != nil }.map { key in
            let value = "\(dng[key] ?? "")".split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return "\(key) \(value.prefix(80))"
        }.joined(separator: "; ")
    }

    /// The photo as linear Rec.2020, with its first row at the top and not turned yet.
    /// `scale` is 1 for full size. Returns when the GPU is done.
    static func texture(_ raw: CIRAWFilter, scale: Double, context: CIContext,
                        storage: MTLStorageMode = .private) throws -> any MTLTexture {
        raw.orientation = .up
        raw.scaleFactor = Float(min(max(scale, 0.01), 1))
        guard let image = raw.outputImage else { throw DevelopError.unreadable }
        return try texture(image, context: context, storage: storage)
    }

    static func texture(_ image: CIImage, context: CIContext, storage: MTLStorageMode = .private) throws -> any MTLTexture {
        // A scaled picture may end in the middle of a pixel.
        let extent = image.extent
        guard !extent.isInfinite, extent.width >= 1, extent.height >= 1 else { throw DevelopError.unreadable }
        let area = CGRect(x: extent.minX.rounded(.up), y: extent.minY.rounded(.up),
                          width: extent.width.rounded(.down), height: extent.height.rounded(.down))
        let shape = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: Int(area.width), height: Int(area.height), mipmapped: false)
        shape.usage = [.shaderRead, .shaderWrite, .renderTarget]
        shape.storageMode = storage
        guard let texture = GPU.device.makeTexture(descriptor: shape) else { throw DevelopError.noMemory }
        let destination = CIRenderDestination(mtlTexture: texture, commandBuffer: nil)
        destination.colorSpace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)
        destination.isFlipped = true        // the first row in memory is the top one
        destination.isClamped = false
        let task = try context.startTask(toRender: image, from: area, to: destination, at: .zero)
        _ = try task.waitUntilCompleted()
        return texture
    }

    /// One context per developer. It keeps nothing between photos, because each is rendered once.
    static func makeContext() -> CIContext {
        var options: [CIContextOption: Any] = [
            .workingFormat: CIFormat.RGBAh,
            .cacheIntermediates: false,
            // Apple's advice for exporting RAW. The default of 256 MB is slow. Objective-C calls it memoryLimit.
            .memoryTarget: 512,
            .name: "develop",
        ]
        if let space = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020) { options[.workingColorSpace] = space }
        return CIContext(mtlCommandQueue: GPU.workQueue, options: options)
    }

    /// What bench check 13 compares: a grey card in the middle of the frame, shot in both RAW modes.
    struct Card: Codable, Sendable, Equatable {
        var red: Double             // linear, the average of the middle tenth
        var green: Double
        var blue: Double
        var brightest: Double       // anywhere
        /// Green light that `toneShares` of the picture stay below, from the shadows to the highlights. Two settings for
        /// one file are straight against each other as long as these keep the same ratio.
        var tones: [Double] = []
        /// Stops from this card to the other.
        func stops(to other: Card) -> Double { log2(max(other.green, 1e-6) / max(green, 1e-6)) }
    }

    static let toneShares = [0.01, 0.05, 0.1, 0.25, 0.5, 0.75, 0.9, 0.95, 0.99, 0.999]

    /// Takes a moment: never on the main thread.
    static func card(in url: URL, mode: PhotoMode, whiteBalance: TakeSidecar.WhiteBalance? = nil,
                     highlightRange: Float = Self.highlightRange) throws -> Card {
        let raw = try open(url, mode: mode, whiteBalance: whiteBalance, highlightRange: highlightRange)
        let side = max(raw.nativeSize.width, raw.nativeSize.height)
        guard side > 0 else { throw DevelopError.unreadable }
        return card(in: try texture(raw, scale: min(1, 1024 / side), context: makeContext(), storage: .shared))
    }

    /// `texture` must be readable by the CPU.
    static func card(in texture: any MTLTexture) -> Card {
        let width = texture.width, height = texture.height
        var pixels = [SIMD4<Float16>](repeating: .zero, count: width * height)
        texture.getBytes(&pixels, bytesPerRow: width * MemoryLayout<SIMD4<Float16>>.stride,
                         from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let columns = width * 9 / 20 ..< max(width * 11 / 20, width * 9 / 20 + 1)
        let rows = height * 9 / 20 ..< max(height * 11 / 20, height * 9 / 20 + 1)
        var sum = SIMD3<Double>.zero, brightest = 0.0, greens: [Float16] = []
        greens.reserveCapacity(pixels.count)
        for y in 0..<height {
            for x in 0..<width {
                let pixel = pixels[y * width + x]
                let light = SIMD3(Double(pixel.x), Double(pixel.y), Double(pixel.z))
                brightest = max(brightest, light.max())
                greens.append(pixel.y)
                if rows.contains(y), columns.contains(x) { sum += light }
            }
        }
        sum /= Double(rows.count * columns.count)
        greens.sort()
        let tones = toneShares.map { greens.isEmpty ? 0 : Double(greens[Int($0 * Double(greens.count - 1))]) }
        return Card(red: sum.x, green: sum.y, blue: sum.z, brightest: brightest, tones: tones)
    }
}
