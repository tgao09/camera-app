#if canImport(FilmEngineC)
import CamCore
import CoreVideo
import Foundation
import Metal

/// Measures the film engine on this device. Bench check 14 runs it and puts the result in the report.
enum FilmEngineProbe {
    struct Result: Codable, Hashable, Sendable {
        struct Speed: Codable, Hashable, Sendable {
            var look: String
            var width: Int
            var height: Int
            var frames: Int
            var medianMilliseconds: Double
            var slowMilliseconds: Double        // 95 of 100 frames are faster
        }
        var speeds: [Speed]
        var stillMilliseconds: Double           // 12 megapixels, start to finish
        var greyRamp: [Double]                  // green, 0 to 1 as the screen shows it, from Log code 0 to 1
        var greyRampRises: Bool
        var middleGreySpread: Double            // between the lowest and the highest of red, green and blue
        var worstBarEdge: Double                // pixels between where a color bar should end and where it does
        /// Fast enough for the preview, and right in color. Otherwise the baked LUTs are the live looks.
        var isGoodForLive: Bool
    }

    static let limitMilliseconds = 12.0
    static let looks = ["film.day250.print83", "film.slide50", "film.mono400"]

    /// Takes about 10 seconds per look on the phone. It uses the preview's engine, so the preview has no look meanwhile.
    static func run(looks all: [Look], frames: Int = 240, stillWidth: Int = 4032, stillHeight: Int = 3024) async throws -> Result {
        let chosen = looks.compactMap { id in all.first { $0.id == id } }
        return try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(with: Swift.Result {
                    try measure(chosen, frames: frames, stillWidth: stillWidth, stillHeight: stillHeight)
                })
            }
        }
    }

    private static func measure(_ looks: [Look], frames: Int, stillWidth: Int, stillHeight: Int) throws -> Result {
        guard let first = looks.first else { throw FilmEngineError.notAFilmLook }
        let renderer = FilmEngineRenderer(quality: .live)
        var speeds: [Result.Speed] = []
        for (width, height) in [(1280, 720), (1920, 1080)] {
            let pattern = try FilmEnginePattern(width: width, height: height)
            let output = try FilmEnginePattern.target(width: width, height: height)
            for look in looks {
                try renderer.prepareLive(width: width, height: height, look: look, colour: .appleLog2)
                var times: [Double] = []
                for index in 0..<frames {
                    times.append(try draw(index, pattern: pattern, output: output, renderer: renderer))
                }
                times.sort()
                speeds.append(Result.Speed(look: look.id, width: width, height: height, frames: frames,
                                           medianMilliseconds: times.isEmpty ? 0 : times[times.count / 2],
                                           slowMilliseconds: times.isEmpty ? 0 : times[times.count * 95 / 100]))
            }
        }

        let pattern = try FilmEnginePattern(width: 1280, height: 720)
        let output = try FilmEnginePattern.target(width: 1280, height: 720)
        try renderer.prepareLive(width: 1280, height: 720, look: first.withoutTexture, colour: .appleLog2)
        _ = try draw(0, pattern: pattern, output: output, renderer: renderer)
        let picture = FilmEnginePicture(output)
        let ramp = pattern.greyRamp(in: picture)
        let rises = zip(ramp, ramp.dropFirst()).allSatisfy { $0 <= $1 + 0.001 }
        let spread = pattern.middleGrey(in: picture).spread
        let edge = pattern.worstBarEdge(in: picture)

        let photo = try FilmEnginePattern.photo(width: stillWidth, height: stillHeight)
        let strip = 2048
        let start = ContinuousClock.now
        for top in stride(from: 0, to: stillHeight, by: strip) {
            let rows = top..<min(top + strip, stillHeight)
            let target = try FilmEnginePattern.target(width: stillWidth, height: rows.count)
            try renderer.renderStill(input: photo, look: first, rows: rows, output: target, seed: 1)
        }
        let still = (ContinuousClock.now - start) / .milliseconds(1)

        let isFast = speeds.allSatisfy { $0.width != 1280 || $0.medianMilliseconds <= limitMilliseconds }
        return Result(speeds: speeds, stillMilliseconds: still, greyRamp: ramp, greyRampRises: rises,
                      middleGreySpread: spread, worstBarEdge: edge,
                      isGoodForLive: isFast && rises && spread <= 0.03 && edge <= 2)
    }

    /// Returns the GPU time in milliseconds.
    private static func draw(_ index: Int, pattern: FilmEnginePattern, output: any MTLTexture,
                             renderer: FilmEngineRenderer) throws -> Double {
        guard let commands = GPU.previewQueue.makeCommandBuffer() else { throw FilmEnginePattern.Problem.noMemory }
        try renderer.encodeLive(commands, luma: pattern.luma, chroma: pattern.chroma, output: output, frameIndex: index)
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw error }
        return (commands.gpuEndTime - commands.gpuStartTime) * 1000
    }
}

extension Look {
    /// The same colors without grain and halation, so that single pixels can be compared.
    var withoutTexture: Look {
        guard case .film(var film) = kind else { return self }
        film.grain = 0
        film.halation = 0
        var look = self
        look.kind = .film(film)
        return look
    }
}

/// A test picture in Apple Log 2 and the camera's own 4:2:2 format. From the top, each a third of the height:
/// a grey ramp in 32 steps from code 0 to 1, eight color bars, and middle grey.
struct FilmEnginePattern {
    enum Problem: Error { case noMemory }

    static let steps = 32
    static let bars: [(Double, Double, Double)] = [
        (0.7, 0.7, 0.7), (0.7, 0.7, 0.2), (0.2, 0.7, 0.7), (0.2, 0.7, 0.2),
        (0.7, 0.2, 0.7), (0.7, 0.2, 0.2), (0.2, 0.2, 0.7), (0.35, 0.35, 0.35),
    ]

    let width: Int
    let height: Int
    let luma: any MTLTexture
    let chroma: any MTLTexture
    private let owners: CachedTextures          // the textures are only valid while these live

    /// The R'G'B' Log codes of a pixel.
    static func codes(x: Int, y: Int, width: Int, height: Int) -> (Double, Double, Double) {
        switch y * 3 / height {
        case 0:
            let code = Double(x * steps / width) / Double(steps - 1)
            return (code, code, code)
        case 1: return bars[x * bars.count / width]
        default:
            let grey = AppleLog.encode(0.18)
            return (grey, grey, grey)
        }
    }

    init(width: Int, height: Int) throws {
        self.width = width
        self.height = height
        var made: CVPixelBuffer?
        let attributes: [CFString: Any] = [
            kCVPixelBufferMetalCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [String: String](),
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
                            attributes as CFDictionary, &made)
        guard let buffer = made, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw Problem.noMemory }
        let isPainted = Self.paint(buffer, width: width, height: height)
        CVPixelBufferUnlockBaseAddress(buffer, [])

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, GPU.device, nil, &cache)
        guard isPainted, let cache else { throw Problem.noMemory }
        func plane(_ index: Int, _ format: MTLPixelFormat, _ width: Int) throws -> (CVMetalTexture, any MTLTexture) {
            var wrapped: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, buffer, nil, format, width, height,
                                                      index, &wrapped)
            guard let wrapped, let texture = CVMetalTextureGetTexture(wrapped) else { throw Problem.noMemory }
            return (wrapped, texture)
        }
        let first = try plane(0, .r16Unorm, width), second = try plane(1, .rg16Unorm, width / 2)
        luma = first.1
        chroma = second.1
        owners = CachedTextures([first.0, second.0], of: cache)
    }

    private static func paint(_ buffer: CVPixelBuffer, width: Int, height: Int) -> Bool {
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return false }
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        // Only three kinds of row exist.
        for part in 0..<3 {
            let rows = (0..<height).filter { $0 * 3 / height == part }
            guard let sample = rows.first else { continue }
            var lumaRow: [UInt16] = [], chromaRow: [UInt16] = []
            for x in 0..<width {
                let (red, green, blue) = codes(x: x, y: sample, width: width, height: height)
                let y = 0.2627 * red + 0.6780 * green + 0.0593 * blue
                lumaRow.append(UInt16((64 + 876 * y).rounded()) << 6)
                if x.isMultiple(of: 2) {
                    chromaRow.append(UInt16((512 + 896 * (blue - y) / 1.8814).rounded()) << 6)
                    chromaRow.append(UInt16((512 + 896 * (red - y) / 1.4746).rounded()) << 6)
                }
            }
            for row in rows {
                lumaRow.withUnsafeBytes { UnsafeMutableRawBufferPointer(start: luma + row * lumaStride, count: $0.count).copyBytes(from: $0) }
                chromaRow.withUnsafeBytes { UnsafeMutableRawBufferPointer(start: chroma + row * chromaStride, count: $0.count).copyBytes(from: $0) }
            }
        }
        return true
    }

    // MARK: Textures

    static func target(width: Int, height: Int) throws -> any MTLTexture {
        try texture(width: width, height: height, usage: [.renderTarget, .shaderRead])
    }

    /// The same picture in linear Rec.2020, as a developed photo is.
    static func photo(width: Int, height: Int) throws -> any MTLTexture {
        let texture = try texture(width: width, height: height, usage: .shaderRead)
        for part in 0..<3 {
            let rows = (0..<height).filter { $0 * 3 / height == part }
            guard let top = rows.first else { continue }
            var row: [Float16] = []
            for x in 0..<width {
                let code = codes(x: x, y: top, width: width, height: height)
                let light = Gamut.awgTo2020((max(AppleLog.decode(code.0), 0), max(AppleLog.decode(code.1), 0),
                                             max(AppleLog.decode(code.2), 0)))
                row += [Float16(max(light.0, 0)), Float16(max(light.1, 0)), Float16(max(light.2, 0)), 1]
            }
            let block = Array(repeating: row, count: rows.count).flatMap { $0 }
            block.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress {
                    texture.replace(region: MTLRegionMake2D(0, top, width, rows.count), mipmapLevel: 0,
                                    withBytes: base, bytesPerRow: width * 8)
                }
            }
        }
        return texture
    }

    private static func texture(width: Int, height: Int, usage: MTLTextureUsage) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height,
                                                                  mipmapped: false)
        descriptor.usage = usage
        descriptor.storageMode = .shared
        guard let texture = GPU.device.makeTexture(descriptor: descriptor) else { throw Problem.noMemory }
        return texture
    }

    // MARK: Reading the result

    func greyRamp(in picture: FilmEnginePicture) -> [Double] {
        (0..<Self.steps).map { picture[($0 * 2 + 1) * width / Self.steps / 2, height / 6].green }
    }

    func middleGrey(in picture: FilmEnginePicture) -> FilmEnginePicture.Pixel { picture[width / 2, height * 5 / 6] }

    func bar(_ index: Int, in picture: FilmEnginePicture) -> FilmEnginePicture.Pixel {
        picture[(index * 2 + 1) * width / Self.bars.count / 2, height / 2]
    }

    /// Finds where each bar turns into the next one: halfway between the two, in the channel that changes most.
    func worstBarEdge(in picture: FilmEnginePicture) -> Double {
        (1..<Self.bars.count).map { index in
            let place = index * width / Self.bars.count
            let left = bar(index - 1, in: picture).values, right = bar(index, in: picture).values
            let channel = (0..<3).max { abs(right[$0] - left[$0]) < abs(right[$1] - left[$1]) } ?? 0
            let half = (left[channel] + right[channel]) / 2, isRising = right[channel] > left[channel]
            let reach = width / Self.bars.count / 2
            let turn = (place - reach..<place + reach).first { x in
                let value = picture[x, height / 2].values[channel]
                return isRising ? value >= half : value <= half
            }
            return Double(abs((turn ?? place + reach) - place))
        }.max() ?? 0
    }
}

/// The pixels of a finished .rgba16Float texture, as codes from 0 to 1 on the screen's own curve.
struct FilmEnginePicture {
    struct Pixel {
        var values: [Double]
        var green: Double { values[1] }
        var spread: Double { (values.max() ?? 0) - (values.min() ?? 0) }
    }

    let width: Int
    let height: Int
    private let halves: [Float16]

    init(_ texture: any MTLTexture) {
        width = texture.width
        height = texture.height
        var halves = [Float16](repeating: 0, count: texture.width * texture.height * 4)
        halves.withUnsafeMutableBytes { bytes in
            if let base = bytes.baseAddress {
                texture.getBytes(base, bytesPerRow: texture.width * 8,
                                 from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            }
        }
        self.halves = halves
    }

    subscript(x: Int, y: Int) -> Pixel {
        let start = (y * width + x) * 4
        return Pixel(values: halves[start..<start + 3].map { Self.encode(Double($0)) })
    }

    private static func encode(_ light: Double) -> Double {
        let light = min(max(light, 0), 1)
        return light <= 0.0031308 ? 12.92 * light : 1.055 * pow(light, 1 / 2.4) - 0.055
    }
}
#endif
