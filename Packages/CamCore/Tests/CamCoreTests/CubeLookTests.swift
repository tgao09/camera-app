import Foundation
import Testing
@testable import CamCore

private let resources = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../App/Resources").standardized

private func isNear(_ a: (Double, Double, Double), _ b: (Double, Double, Double), _ limit: Double) -> Bool {
    abs(a.0 - b.0) < limit && abs(a.1 - b.1) < limit && abs(a.2 - b.2) < limit
}

@Test func theShippedLUTIsTheNormalView() throws {
    let shipped = try CubeFile(data: Data(contentsOf: resources.appending(path: "LUTs/neutral709.cube")))
    let made = try CubeLook.neutral709()
    // Not exactly equal: the last digit depends on the maths library of the machine.
    #expect(shipped.size == made.size && shipped.title == made.title)
    #expect(zip(shipped.table, made.table).allSatisfy { abs($0 - $1) < 3e-6 })
    // Between its 33 points the LUT cuts the corner of the curve by up to 1% of the light.
    for stops in stride(from: -6.0, through: 6, by: 0.25) {
        let light = 0.18 * exp2(stops)
        let seen = CubeLook.apply(shipped, input: .appleLog2, strength: 1, rec2020: (light, light, light))
        let wanted = min(viewShoulder(light), 1)
        #expect(isNear(seen, (wanted, wanted, wanted), 0.008), "\(stops): \(seen), expected \(wanted)")
    }
}

@Test func looksFileOfTheAppIsValid() throws {
    let catalog = try LookCatalog(data: Data(contentsOf: resources.appending(path: "looks.json")))
    #expect(catalog.dropped.isEmpty)
    let neutral = try #require(catalog.looks.first { $0.id == "cube.neutral709" })
    #expect(neutral.kind == .cube(file: "bundle:neutral709.cube", input: .appleLog2))
}

@Test func eachLUTGetsTheInputItExpects() throws {
    let light = (0.3, 0.18, 0.09)       // Rec.2020
    let log2 = CubeLook.input(light, for: .appleLog2)
    let wide = Gamut.rec2020ToAWG(light)
    #expect(isNear(log2, (AppleLog.encode(wide.0), AppleLog.encode(wide.1), AppleLog.encode(wide.2)), 1e-9))
    #expect(CubeLook.input(light, for: .appleLog) == (AppleLog.encode(0.3), AppleLog.encode(0.18), AppleLog.encode(0.09)))
    // Below the shoulder nothing but primaries and gamma change.
    let display = CubeLook.input(light, for: .rec709)
    let linear = (pow(display.0, 2.4), pow(display.1, 2.4), pow(display.2, 2.4))
    #expect(isNear(linear, Gamut.rec2020To709(light), 1e-5))
}

@Test func strengthMixesWithTheNormalView() throws {
    let black = try CubeFile(title: nil, size: 2) { _, _, _ in (0, 0, 0) }
    let light = (0.5, 0.4, 0.3)
    func seen(_ strength: Double) -> (Double, Double, Double) {
        CubeLook.apply(black, input: .rec709, strength: strength, rec2020: light)
    }
    let normal = normalViewUnclamped(p3: Gamut.rec2020ToP3(light))
    #expect(isNear(seen(0), normal, 1e-9))
    #expect(isNear(seen(1), (0, 0, 0), 1e-9))
    #expect(isNear(seen(0.25), (normal.0 * 0.75, normal.1 * 0.75, normal.2 * 0.75), 1e-9))
    // A Rec.709 LUT that changes nothing gives the normal view back.
    let identity = try CubeFile(title: nil, size: 33) { ($0, $1, $2) }
    #expect(isNear(CubeLook.apply(identity, input: .rec709, strength: 1, rec2020: light), normal, 1e-4))
}

@Test func aLog2FrameReachesTheLUTUntouched() throws {
    let identity = try CubeFile(title: nil, size: 2) { ($0, $1, $2) }
    let seen = CubeLook.apply(identity, input: .appleLog2, strength: 1, rec2020: (0, 0, 0), log2Code: (0.5, 0.5, 0.5))
    #expect(isNear(seen, (pow(0.5, 2.4), pow(0.5, 2.4), pow(0.5, 2.4)), 1e-5))
}

@Test(arguments: [
    ("AppleLog2_to_Rec709", CubeInput.appleLog2), ("Apple Log 2 - Warm", .appleLog2), ("Day 250", .appleLog2),
    ("log2-709 v3", .appleLog2), ("Apple-Log_to_709", .appleLog), ("AppleLog Kodak 2383", .appleLog),
    ("Apple Log 2383", .appleLog), ("ALog-Rec709", .appleLog), ("Teal Rec.709", .rec709), ("709_punch_33", .rec709),
    ("SLog2 to Rec709", .appleLog2), ("S-Log3_709", .appleLog2), ("Analog dream", .appleLog2), ("", .appleLog2),
]) func theNameSuggestsTheInput(name: String, expected: CubeInput) {
    #expect(CubeInput.guess(from: nil, name) == expected)
    #expect(CubeInput.guess(from: name, "file 12") == expected)
}
