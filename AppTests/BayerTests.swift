import CamCore
import CoreMedia
import CoreVideo
import Foundation
import Metal
import Testing
@testable import ProCam

private struct NoBuffer: Error {}

/// Repeatable random numbers, so a failure can be looked at again.
private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private struct RawPicture {
    let width: Int
    let height: Int
    let samples: [UInt16]
    func sample(_ x: Int, _ y: Int) -> UInt16 { samples[y * width + x] }

    /// Every value from 0 to 4095, with no two neighbours alike: the hardest picture for a demosaic.
    static func noise(width: Int = 96, height: Int = 48, seed: UInt64) -> RawPicture {
        var dice = Dice(state: seed)
        return RawPicture(width: width, height: height,
                          samples: (0..<width * height).map { _ in UInt16.random(in: 0...4095, using: &dice) })
    }

    func write(to base: UnsafeMutableRawPointer, bytesPerRow: Int, packing: BayerPacking) {
        for y in 0..<height {
            for x in stride(from: 0, to: width, by: 2) {
                let bytes = packing.bytes(sample(x, y), sample(x + 1, y))
                for (i, byte) in bytes.enumerated() {
                    base.storeBytes(of: byte, toByteOffset: y * bytesPerRow + x / 2 * 3 + i, as: UInt8.self)
                }
            }
        }
    }

    func pixelBuffer(_ packing: BayerPacking) throws -> CVPixelBuffer {
        // Not marked as Metal compatible, because Metal has no texture format for it.
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [String: String]()]
        var made: CVPixelBuffer?
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, BayerDeveloper.rawFormat,
                                         attributes as CFDictionary, &made)
        #expect(status == kCVReturnSuccess)
        let buffer = try #require(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw NoBuffer() }
        write(to: base, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), packing: packing)
        return buffer
    }
}

/// Camera values that differ in every channel, so a swap shows.
private func parameters(_ pattern: BayerPattern, _ packing: BayerPacking) throws -> BayerParameters {
    let camera = Matrix3([0.62, 0.24, 0.09, 0.27, 0.79, -0.06, 0.01, -0.09, 1.17])
    return try #require(BayerParameters(pattern: pattern, packing: packing, blackLevel: 256, whiteLevel: 4095,
                                        redFactor: 2.1, blueFactor: 1.6, cameraToXYZ: camera, exposure: 1.654))
}

private func develop(_ raw: CVPixelBuffer, _ parameters: BayerParameters, codec: VideoCodec,
                     quarter: Bool, with developer: BayerDeveloper) throws -> CVPixelBuffer {
    let part = quarter ? 2 : 1
    let output = try BayerOutputPool(width: CVPixelBufferGetWidth(raw) / part,
                                     height: CVPixelBufferGetHeight(raw) / part, codec: codec).next()
    let commands = try #require(GPU.workQueue.makeCommandBuffer())
    try developer.encode(commandBuffer: commands, raw: raw, parameters: parameters, into: output)
    commands.commit()
    commands.waitUntilCompleted()
    #expect(commands.status == .completed)
    return output
}

/// Compares the corners and `count` random places with the reference. All must be within one 10-bit code.
private func check(_ output: CVPixelBuffer, _ picture: RawPicture, _ parameters: BayerParameters, codec: VideoCodec,
                   quarter: Bool, count: Int, dice: inout Dice) throws {
    let reference = BayerReference(width: picture.width, height: picture.height, parameters: parameters,
                                   raw: picture.sample)
    let width = CVPixelBufferGetWidth(output), height = CVPixelBufferGetHeight(output)
    let halvesRows = codec == .hevc10
    CVPixelBufferLockBaseAddress(output, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(output, .readOnly) }
    guard let luma = CVPixelBufferGetBaseAddressOfPlane(output, 0),
          let chroma = CVPixelBufferGetBaseAddressOfPlane(output, 1) else { throw NoBuffer() }
    var places = [(0, 0), (width - 1, 0), (0, height - 1), (width - 1, height - 1)]
    for _ in 0..<count { places.append((Int.random(in: 0..<width, using: &dice), Int.random(in: 0..<height, using: &dice))) }
    var worst = 0, stray = 0
    for (x, y) in places {
        let column = x / 2, row = halvesRows ? y / 2 : y
        let lumaAt = luma + y * CVPixelBufferGetBytesPerRowOfPlane(output, 0) + x * 2
        let chromaAt = chroma + row * CVPixelBufferGetBytesPerRowOfPlane(output, 1) + column * 4
        let stored = [lumaAt.load(as: UInt16.self), chromaAt.load(as: UInt16.self),
                      chromaAt.load(fromByteOffset: 2, as: UInt16.self)]
        let colour = reference.chroma(column: column, row: row, halvesRows: halvesRows, quarter: quarter)
        let wanted = [reference.luma(x: x, y: y, quarter: quarter), colour.cb, colour.cr]
        for (value, want) in zip(stored, wanted) {
            worst = max(worst, abs(Int(value >> 6) - want))
            if value & 63 != 0 { stray += 1 }
        }
    }
    #expect(worst <= 1, "\(parameters.pattern) \(parameters.packing) \(codec) quarter: \(quarter)")
    #expect(stray == 0)
}

@Test func uniformsHaveTheShadersLayout() {
    #expect(MemoryLayout<BayerUniforms>.stride == 96)
    #expect(MemoryLayout<BayerUniforms>.offset(of: \.black) == 64)
    #expect(MemoryLayout<BayerUniforms>.offset(of: \.red) == 80)
}

@Test func developMatchesTheReference() throws {
    let developer = try BayerDeveloper()
    var dice = Dice(state: 14)
    for pattern in [BayerPattern.rggb, .grbg, .gbrg, .bggr] {
        for packing in BayerPacking.allCases {
            let picture = RawPicture.noise(seed: UInt64(pattern.rawValue + 1))
            let raw = try picture.pixelBuffer(packing)
            let set = try parameters(pattern, packing)
            for codec in [VideoCodec.proRes422HQ, .hevc10] {
                for quarter in [false, true] {
                    let output = try develop(raw, set, codec: codec, quarter: quarter, with: developer)
                    try check(output, picture, set, codec: codec, quarter: quarter, count: 1000, dice: &dice)
                }
            }
        }
    }
}

@Test func oddRowLengthsAreCopied() throws {
    let picture = RawPicture.noise(seed: 5)
    let bytesPerRow = picture.width / 8 * 12 + 2      // Metal can't read this in place
    let memory = UnsafeMutableRawPointer.allocate(byteCount: bytesPerRow * picture.height, alignment: 16)
    defer { memory.deallocate() }
    picture.write(to: memory, bytesPerRow: bytesPerRow, packing: .littleEndian)
    var made: CVPixelBuffer?
    CVPixelBufferCreateWithBytes(kCFAllocatorDefault, picture.width, picture.height, BayerDeveloper.rawFormat, memory,
                                 bytesPerRow, nil, nil, nil, &made)
    let raw = try #require(made)
    let developer = try BayerDeveloper()
    let set = try parameters(.gbrg, .littleEndian)
    var dice = Dice(state: 5)
    let output = try develop(raw, set, codec: .hevc10, quarter: false, with: developer)
    #expect(developer.copiesInput)
    try check(output, picture, set, codec: .hevc10, quarter: false, count: 200, dice: &dice)
}

@Test func developedFramesAreTaggedAndWrongOnesRefused() throws {
    let developer = try BayerDeveloper()
    let raw = try RawPicture.noise(seed: 1).pixelBuffer(.littleEndian)
    let set = try parameters(.rggb, .littleEndian)
    let output = try develop(raw, set, codec: .proRes422HQ, quarter: false, with: developer)
    let transfer = CVBufferCopyAttachment(output, kCVImageBufferLogTransferFunctionKey, nil) as? String
    #expect(transfer == kCVImageBufferLogTransferFunction_AppleLog2 as String)

    let commands = try #require(GPU.workQueue.makeCommandBuffer())
    let small = try BayerOutputPool(width: 32, height: 16, codec: .hevc10).next()
    #expect(throws: BayerError.badOutput) {
        try developer.encode(commandBuffer: commands, raw: raw, parameters: set, into: small)
    }
    #expect(throws: BayerError.notBayer) {
        try developer.encode(commandBuffer: commands, raw: output, parameters: set, into: output)
    }
}

@Test func frameValuesAreReadAndFilled() throws {
    let raw = try RawPicture.noise(seed: 2).pixelBuffer(.littleEndian)
    #expect(BayerFrameValues(of: raw).missing.count == 6)
    let matrix: [Float] = [0.5, 0.25, 0.125, 0.25, 0.75, 0, 0, -0.125, 1]
    CVBufferSetAttachment(raw, kCVPixelBufferVersatileBayerKey_BayerPattern, NSNumber(value: 2), .shouldPropagate)
    CVBufferSetAttachment(raw, kCVPixelBufferProResRAWKey_WhiteBalanceRedFactor, NSNumber(value: Float(2)), .shouldPropagate)
    CVBufferSetAttachment(raw, kCVPixelBufferProResRAWKey_WhiteBalanceBlueFactor, NSNumber(value: Float(1.5)), .shouldPropagate)
    CVBufferSetAttachment(raw, kCVPixelBufferProResRAWKey_ColorMatrix,
                          matrix.withUnsafeBytes { Data($0) } as CFData, .shouldPropagate)
    let values = BayerFrameValues(of: raw)
    #expect(values.pattern == .gbrg)
    #expect(values.cameraToXYZ == Matrix3(matrix.map(Double.init)))
    #expect(values.missing == ["black level", "white level"])
    #expect(values.parameters(packing: .mipi, exposure: 1) == nil)
    var file = BayerFrameValues()
    file.blackLevel = 4096
    file.whiteLevel = 65520
    file.redFactor = 9
    let full = try #require(values.filled(from: file).parameters(packing: .mipi, exposure: 1))
    #expect(full.black == 256 && full.redGain == 2)
}

@Test func packingIsDetectedInAPixelBuffer() throws {
    var dice = Dice(state: 3)
    let picture = RawPicture(width: 96, height: 48, samples: (0..<96 * 48).map { i in
        UInt16(400 + i % 96 * 20 + Int.random(in: 0..<30, using: &dice))
    })
    for packing in BayerPacking.allCases {
        #expect(BayerPacking.detect(in: try picture.pixelBuffer(packing)) == packing)
    }
}

@Test func benchmarkCountsFramesAndGaps() async throws {
    let benchmark = BayerBenchmark(developer: try BayerDeveloper())
    let raw = try RawPicture.noise(seed: 9).pixelBuffer(.littleEndian)
    var description: CMVideoFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: raw,
                                                 formatDescriptionOut: &description)
    let format = try #require(description)
    var frames: [CameraFrame] = []
    for index in [0, 1, 2, 4, 5] {                    // number 3 never comes
        let time = CMTime(value: CMTimeValue(index), timescale: 24)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 24), presentationTimeStamp: time,
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: raw,
                                                 formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        frames.append(CameraFrame(sampleBuffer: try #require(sample), pixelBuffer: raw, kind: .bayer12,
                                  colour: .untagged,
                                  info: FrameInfo(ptsSeconds: time.seconds, lens: .wide24, iso: 200,
                                                  shutterSeconds: 1.0 / 48, aperture: 2.8, infoIsFromFrame: true)))
    }
    let sent = frames
    let result = try await within {
        async let measured = benchmark.run(seconds: 3)
        while await !benchmark.hasBegun() { try await Task.sleep(for: .milliseconds(10)) }
        for frame in sent {
            benchmark.consume(frame)
            try await Task.sleep(for: .milliseconds(60))
        }
        return try await measured
    }
    #expect(result.developed + result.skippedBusy + result.failed == 5)
    #expect(result.developed >= 1)
    #expect(result.failed == 0, "\(result.lastError ?? "")")
    // The gap, plus the quiet rest of the time.
    #expect(result.missingFromCamera >= 1)
    #expect(result.gpu95thMs >= result.gpuMedianMs)
    #expect(!result.hasColourValues)
    #expect(result.secondsToFirstFrame != nil)
    #expect(result.heat.count >= 2)
}
