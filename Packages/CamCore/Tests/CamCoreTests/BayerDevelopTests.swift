import Foundation
import Testing
@testable import CamCore

private func near(_ a: Double, _ b: Double, _ tolerance: Double) -> Bool { abs(a - b) <= tolerance }
private let patterns = [BayerPattern.rggb, .grbg, .gbrg, .bggr]

private func parameters(_ pattern: BayerPattern = .rggb, exposure: Double = 1.65) throws -> BayerParameters {
    try #require(BayerParameters(pattern: pattern, packing: .littleEndian, blackLevel: 256, whiteLevel: 4095,
                                 redFactor: 2.1, blueFactor: 1.6, cameraToXYZ: Gamut.awgToXYZ, exposure: exposure))
}

private func words(_ samples: [UInt16], _ packing: BayerPacking) -> (UInt32, UInt32, UInt32) {
    let bytes = stride(from: 0, to: 8, by: 2).flatMap { packing.bytes(samples[$0], samples[$0 + 1]) }
    func word(_ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(bytes[at + $1]) << (8 * $1) } }
    return (word(0), word(4), word(8))
}

@Test func bothPackingsRoundTrip() {
    let samples: [UInt16] = [0x123, 0xABC, 0xFFF, 0x001, 0x800, 0x7FF, 0x456, 0xDEF]
    for packing in BayerPacking.allCases {
        let w = words(samples, packing)
        #expect(packing.unpack(w.0, w.1, w.2) == samples)
    }
    let little = words(samples, .littleEndian)
    #expect(unpackBTP2(little.0, little.1, little.2) == samples)
    // High byte, high byte, then the low half of the second sample above that of the first.
    #expect(BayerPacking.mipi.bytes(0x123, 0xABC) == [0x12, 0xAB, 0xC3])
}

@Test func packingIsFoundFromThePicture() {
    // A dark frame, a bright one and a gradient, each with a little noise.
    for (base, slope) in [(256, 0), (3000, 0), (400, 12)] {
        for packing in BayerPacking.allCases {
            let groups = (0..<64).map { group in
                words((0..<8).map { i in
                    UInt16(base + slope * group + (i % 2) * 150 + (group * 31 + i * 17) % 23)
                }, packing)
            }
            #expect(BayerPacking.detect(groups) == packing)
        }
    }
    for value: UInt16 in [0, 256, 4095] {            // nothing to see
        let groups = [(UInt32, UInt32, UInt32)](repeating: words([UInt16](repeating: value, count: 8), .mipi), count: 64)
        #expect(BayerPacking.detect(groups) == nil)
    }
    #expect(BayerPacking.detect([]) == nil)
}

@Test func parametersAreScaled() throws {
    let wide = try #require(BayerParameters(pattern: .rggb, packing: .mipi, blackLevel: 4096, whiteLevel: 65520,
                                            redFactor: 0.8, blueFactor: 1.6, cameraToXYZ: Gamut.awgToXYZ, exposure: 1))
    #expect(wide.black == 256 && wide.white == 4095)
    #expect(near(wide.redGain, 1, 1e-12) && near(wide.greenGain, 1.25, 1e-12) && near(wide.blueGain, 2, 1e-12))
    // A matrix on another scale gives the same picture.
    let doubled = Matrix3(Gamut.awgToXYZ.rows.map { $0 * 2 })
    let other = try #require(BayerParameters(pattern: .rggb, packing: .mipi, blackLevel: 256, whiteLevel: 4095,
                                             redFactor: 1, blueFactor: 1, cameraToXYZ: doubled, exposure: 1))
    #expect(zip(other.cameraToAWG.rows, [1, 0, 0, 0, 1, 0, 0, 0, 1]).allSatisfy { near($0, $1, 1e-5) })
    #expect(BayerParameters(pattern: .rggb, packing: .mipi, blackLevel: 100, whiteLevel: 100, redFactor: 1,
                            blueFactor: 1, cameraToXYZ: doubled, exposure: 1) == nil)
    #expect(BayerParameters(pattern: .rggb, packing: .mipi, blackLevel: 0, whiteLevel: 100, redFactor: .nan,
                            blueFactor: 1, cameraToXYZ: doubled, exposure: 1) == nil)
}

@Test func sensorWhiteLandsOnTheClipPoint() throws {
    let curve = ClipCurve.model(ClipModel(headroomStops: 3.2, kneeISO: 400), rms: 0)
    for iso in [100.0, 400, 800] {
        for pattern in patterns {
            let frame = BayerReference(width: 16, height: 8,
                                       parameters: try parameters(pattern, exposure: curve.linearClip(iso: iso))) { _, _ in 4095 }
            let expected = AppleLog.lumaCode10(curve.code(iso: iso))
            for (x, y) in [(0, 0), (7, 3), (15, 7)] { #expect(abs(frame.luma(x: x, y: y) - expected) <= 1) }
            #expect(abs(frame.luma(x: 3, y: 1, quarter: true) - expected) <= 1)
            #expect(frame.chroma(column: 7, row: 3, halvesRows: true) == (512, 512))
        }
    }
}

@Test func blackAndPureColoursDevelopRight() throws {
    for pattern in patterns {
        let set = try parameters(pattern)
        let dark = BayerReference(width: 16, height: 8, parameters: set) { _, _ in 256 }
        #expect(dark.luma(x: 5, y: 5) == 196)
        // Red light only: every way to develop agrees, and the matrix isn't turned round.
        let red = BayerReference(width: 16, height: 8, parameters: set) { x, y in
            pattern.channel(x: x, y: y) == 0 ? 1000 : 256
        }
        let expected = AppleLog.encode((1000.0 - 256) / (4095 - 256) * 2.1 * 1.65)
        let full = red.quarterCodes(x: 3, y: 2)
        #expect(near(full.r, expected, 1e-5) && near(full.g, 0.1504765, 1e-4) && near(full.b, 0.1504765, 1e-4))
    }
}

@Test func linearClipFollowsTheCurve() {
    let model = ClipCurve.model(ClipModel(headroomStops: 3.2, kneeISO: 400), rms: 0)
    #expect(near(AppleLog.encode(model.linearClip(iso: 800)), model.code(iso: 800), 1e-9))
    #expect(model.linearClip(iso: 6400) > 12)      // goes on where the curve ends
    let samples = ClipCurve.samples([ClipSample(iso: 100, code: 0.76), ClipSample(iso: 800, code: 0.9),
                                     ClipSample(iso: 3200, code: 1)])
    #expect(near(AppleLog.encode(samples.linearClip(iso: 300)), samples.code(iso: 300), 1e-9))
    #expect(near(samples.linearClip(iso: 3200), AppleLog.decode(0.9) * 4, 1e-9))
}

@Test func benchmarkNumbers() {
    let times = (1...100).map(Double.init).reversed()
    var result = BayerBenchmarkResult()
    result.setGPUTimes(Array(times))
    #expect(result.gpuMedianMs == 50 && result.gpu95thMs == 95)
    #expect(BayerBenchmarkResult.percentile(0.95, of: []) == 0)
    #expect(BayerBenchmarkResult.percentile(0.5, of: [7]) == 7)
    #expect(BayerBenchmarkResult.missing(between: 1, and: 1 + 1.0 / 24, framesPerSecond: 24) == 0)
    #expect(BayerBenchmarkResult.missing(between: 1, and: 1 + 3.0 / 24, framesPerSecond: 24) == 2)
}
