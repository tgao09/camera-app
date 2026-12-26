import Foundation
import Testing
@testable import CamCore

private func near(_ a: Double, _ b: Double, _ tolerance: Double = 1e-6) -> Bool { abs(a - b) <= tolerance }

@Test(arguments: [(-0.06, 0), (-0.02, 0.062691), (0, 0.1504765), (0.005, 0.1783337), (0.01, 0.2085553),
                  (0.02, 0.2593227), (0.18, 0.4882725), (0.5, 0.6102205), (0.9, 0.6816868), (1, 0.694553),
                  (4, 0.864676), (12, 1.0)])
func logEncode(linear: Double, code: Double) {
    #expect(near(AppleLog.encode(linear), code, 2e-6))
    if linear > AppleLog.r0 { #expect(near(AppleLog.decode(AppleLog.encode(linear)), linear, 1e-9)) }
}

@Test func matricesInvertAndKeepWhite() {
    let pairs = [(Gamut.awgToXYZ, Gamut.xyzToAWG), (Gamut.awgTo2020, Gamut.rec2020ToAWG),
                 (Gamut.awgToP3, Gamut.p3ToAWG), (Gamut.awgTo709, Gamut.rec709ToAWG)]
    for (forward, back) in pairs {
        let identity = forward.times(back).rows
        for i in 0..<9 { #expect(near(identity[i], i % 4 == 0 ? 1 : 0, 2e-6)) }
    }
    for matrix in [Gamut.awgTo2020, Gamut.awgToP3, Gamut.awgTo709, Gamut.rec2020ToP3, Gamut.rec2020To709] {
        let white = matrix((1, 1, 1))
        #expect(near(white.0, 1, 2e-6) && near(white.1, 1, 2e-6) && near(white.2, 1, 2e-6))
    }
    let via = Gamut.rec2020ToP3.times(Gamut.awgTo2020).rows
    for i in 0..<9 { #expect(near(via[i], Gamut.awgToP3.rows[i], 3e-6)) }
}

@Test(arguments: [(100, 0.75617, 726), (320, 0.78646, 753), (400, 0.81388, 777), (640, 0.87169, 828),
                  (800, 0.89916, 852), (1600, 0.98455, 926), (3200, 1.0, 940)])
func clipTable(iso: Double, code: Double, luma: Int) {
    let value = ClipModel(headroomStops: 3.2, kneeISO: 250).code(iso: iso)
    #expect(near(value, code, 1e-5))
    #expect(AppleLog.lumaCode10(value) == luma)
}

@Test func clipFitRecoversTheTruth() throws {
    let data: [(Double, Double)] = [(55, 0.77575), (80, 0.77608), (100, 0.77331), (125, 0.77165), (160, 0.77099),
        (200, 0.77324), (250, 0.79254), (320, 0.82205), (400, 0.85277), (500, 0.88009), (640, 0.91132),
        (800, 0.93588), (1000, 0.96521), (1250, 0.99257), (1600, 0.99699)]
    let curve = try #require(ClipCurve.fit(data.map { ClipSample(iso: $0.0, code: $0.1) }))
    guard case .model(let model, let rms) = curve else { Issue.record("expected a model"); return }
    #expect(near(model.headroomStops, 3.4, 0.03))
    #expect(near(model.kneeISO, 210, 10))
    #expect(rms < 0.003)
}

@Test func clipFitFallsBackToSamples() throws {
    let odd = [(50.0, 0.70), (100, 0.80), (200, 0.72), (400, 0.90), (800, 0.80)]
    let curve = try #require(ClipCurve.fit(odd.map { ClipSample(iso: $0.0, code: $0.1) }))
    guard case .samples(let list) = curve else { Issue.record("expected samples"); return }
    #expect(list.map(\.code) == [0.70, 0.80, 0.80, 0.90, 0.90])
    #expect(near(curve.code(iso: 283), 0.85, 1e-3))
    #expect(ClipCurve.fit([ClipSample(iso: 100, code: 0.8)]) == nil)
}

@Test func amberSitsAThirdOfAStopUnderClip() {
    #expect(near(ZebraThresholds(clipCode: 0.7561687).amber, 0.7278527, 1e-6))
}

@Test func bayerUnpackAndDemosaic() {
    let bytes: [UInt32] = [0x23, 0xc1, 0xab, 0xff, 0x1f, 0, 0, 0xf8, 0x7f, 0x56, 0xf4, 0xde]
    let word = { (i: Int) in bytes[i] | bytes[i + 1] << 8 | bytes[i + 2] << 16 | bytes[i + 3] << 24 }
    #expect(unpackBTP2(word(0), word(4), word(8)) == [0x123, 0xABC, 0xFFF, 0x001, 0x800, 0x7FF, 0x456, 0xDEF])
    // The filters are exact on a grey linear ramp, whatever the pattern and site.
    for pattern in [BayerPattern.rggb, .grbg, .gbrg, .bggr] {
        for y in 10..<12 { for x in 10..<12 {
            let ramp = { (dx: Int, dy: Int) in 0.1 + 0.01 * Double(x + dx) + 0.02 * Double(y + dy) }
            let out = malvar(x: x, y: y, pattern: pattern, ramp)
            #expect(near(out.r, ramp(0, 0), 1e-12) && near(out.g, ramp(0, 0), 1e-12) && near(out.b, ramp(0, 0), 1e-12))
        } }
    }
}

@Test func viewShoulderValues() {
    for (x, y) in [(0.18, 0.18), (0.6, 0.6), (0.9, 0.77143), (1, 0.8), (2, 0.91111), (4, 0.95789), (12, 0.98644)] {
        #expect(near(viewShoulder(x), y, 1e-5))
    }
}

@Test func framing() {
    func size(_ guide: FramingGuide, _ w: Int, _ h: Int) -> [Int] {
        let r = guide.rect(width: w, height: h)
        return [r.width, r.height]
    }
    #expect(size(.r9x16, 3840, 2160) == [1214, 2160])
    #expect(size(.r239, 3840, 2160) == [3840, 1606])
    #expect(size(.r16x9, 1920, 1440) == [1920, 1080])
    #expect(size(.r9x16, 1920, 1440) == [810, 1440])
    #expect(size(.r16x9, 4224, 3024) == [4224, 2376])
    #expect(size(.r239, 4224, 3024) == [4224, 1766])
    #expect(size(.r4x5, 4224, 3024) == [2418, 3024])
}

@Test func shutterStorageTimecode() {
    #expect(near(Shutter.seconds(angle: 180, fps: 24), 1 / 48.0))
    #expect(near(Shutter.seconds(angle: 172.8, fps: 24), 1 / 50.0))
    let uhd = VideoMode(source: .log2, width: 3840, height: 2160, rate: .fps24, codec: .proRes422HQ)
    #expect(near(StorageEstimate.bytesPerSecond(uhd) / 1e6, 88.3, 0.1))
    #expect(near(StorageEstimate.seconds(remainingBytes: 37_000_000_000, reserveBytes: 2_000_000_000, mode: uhd) / 60, 6.6, 0.05))
    #expect(timecode(frames: 24 * 3661 + 5, rate: .fps24) == "01:01:01:05")
    #expect(timecode(frames: 48, rate: FrameRate(frames: 24000, seconds: 1001)) == "00:00:02:00")
}

@Test func builtInCalibrationMatchesTheScreenshot() {
    // tony's Dec 25 frame clipped at about 75% at ISO 320.
    let limits = LensCalibration.builtIn(.wide24).thresholds(iso: 320)
    #expect(near(limits.green.red, 0.75617 - 2.0 / 876, 1e-5))
    #expect(limits.green.amber < limits.green.red)
}
