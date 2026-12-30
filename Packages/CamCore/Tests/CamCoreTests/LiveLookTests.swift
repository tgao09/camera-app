import Foundation
import Testing
@testable import CamCore

// MARK: The numbers

@Test func onlyLampsHaveHiddenLight() {
    // Diffuse white is 0.9, and a lamp at low ISO ends at about 1.65.
    #expect(LiveLookMath.lampLight(0.9) == 0 && LiveLookMath.lampLight(1) == 0)
    #expect(LiveLookMath.lampLight(1.02) < 0.1)
    #expect(LiveLookMath.lampLight(1.65) > 11.9)
    let steps = (0...300).map { LiveLookMath.lampLight(0.8 + Double($0) * 0.04) }
    #expect(zip(steps, steps.dropFirst()).allSatisfy { $0 <= $1 && $1 - $0 < 1.3 })
    #expect(abs((steps.last ?? 0) - 24.6) < 0.3)
}

@Test func halationGrowsFasterFurtherOut() {
    #expect(LiveLookMath.halation(0) == (0, 0))
    let film = LiveLookMath.halation(1), withoutBacking = LiveLookMath.halation(2)
    #expect(film.far < film.near / 4)
    #expect(withoutBacking.far / film.far > withoutBacking.near / film.near)
    #expect(LiveLookMath.haloLight(-1, most: 6) == 0 && LiveLookMath.haloLight(1000, most: 6) < 6)
}

@Test func glowsKeepAllTheirLight() {
    // The widest has no other to take light from, and the first is used alone.
    let shares = LiveLookMath.glowShares
    #expect(shares.first?.mist == 1 && shares.first?.halation == 1 && shares.last?.mist == 1 && shares.last?.halation == 1)
    #expect(shares.allSatisfy { (0...1).contains($0.mist) && (0...1).contains($0.halation) })
}

@Test func vignetteFollowsTheLens() {
    func corner(_ focal: Double, _ amount: Double = 1) -> Double {
        LiveLookMath.vignette(radius: 1, amount: amount, focalLength35: focal)
    }
    #expect(LiveLookMath.vignette(radius: 0, amount: 1, focalLength35: 13) == 1)
    #expect(corner(24, 0) == 1)
    #expect(abs(corner(24) - 0.3045) < 0.001)
    #expect(abs(corner(24, 0.5) - 0.6522) < 0.001)
    #expect(corner(13) < corner(24) && corner(24) < corner(48) && corner(100) > 0.9)
}

@Test func grainIsStrongestInTheMiddle() {
    #expect(LiveLookMath.grain(code: 0, noise: 1, amount: 2) == 0)
    #expect(LiveLookMath.grain(code: 1, noise: -1, amount: 2) == 1)
    #expect(abs(LiveLookMath.grain(code: 0.5, noise: 1, amount: 1) - 0.52) < 1e-9)
    #expect(LiveLookMath.grainScale(width: 960) == 1 && LiveLookMath.grainScale(width: 2144) == 1)
    #expect(LiveLookMath.grainScale(width: 3840) == 2)
    let one = LiveLookMath.grainOffset(frameIndex: 7, side: 512), same = LiveLookMath.grainOffset(frameIndex: 7, side: 512)
    let next = LiveLookMath.grainOffset(frameIndex: 8, side: 512)
    #expect(one == same && one != next)
    #expect((0..<512).contains(one.x) && (0..<512).contains(one.y))
}

@Test func noiseHasNoBlotches() {
    let side = 64, noise = LiveLookMath.blueNoise(side: side)
    #expect(noise.count == side * side)
    #expect(noise.min() == -1 && noise.max() == 1)
    #expect(abs(noise.reduce(0, +)) < 0.01)
    /// How much the averages of 4 x 4 blocks vary, compared with values that know nothing of each other.
    var blocks = 0.0
    for y in stride(from: 0, to: side, by: 4) {
        for x in stride(from: 0, to: side, by: 4) {
            var sum = 0.0
            for dy in 0..<4 { for dx in 0..<4 { sum += Double(noise[(y + dy) * side + x + dx]) } }
            blocks += (sum / 16) * (sum / 16)
        }
    }
    let average = blocks / Double(side * side / 16), chance = 1.0 / 3 / 16
    #expect(average < chance / 4, "\(average / chance)")
}

@Test func oldLooksHaveNoEffects() throws {
    let old = #"{"id":"cube.1","name":"x","kind":{"cube":{"file":"a.cube","input":"rec709"}},"strength":1}"#
    var look = try JSONDecoder().decode(Look.self, from: Data(old.utf8))
    #expect(look.effects == nil)
    look.effects = LookEffects(grain: 1, halation: 2)
    #expect(try JSONDecoder().decode(Look.self, from: JSONEncoder().encode(look)) == look)
    #expect(LookCatalog.problem(with: look) == nil)
    look.effects?.mist = 1.5
    #expect(LookCatalog.problem(with: look) == "mist is outside 0 to 1")
}

// MARK: Heat and time

private struct Run {
    var governor = LookGovernor()
    var now = 1000.0
    init(_ steps: [LookStep] = [.noMist, .noTexture, .lut]) { governor.use(steps) }

    /// 24 frames a second. Returns every change with its second.
    mutating func go(_ seconds: Double, hot: Bool = false, gpu: Double = 5) -> [String] {
        let start = now
        var changes: [String] = []
        for frame in 1...Int(seconds * 24) {
            now = start + Double(frame) / 24
            governor.add(gpuMilliseconds: gpu)
            let old = governor.step
            governor.update(isHot: hot, now: now)
            if governor.step != old { changes.append("\(governor.step) \(Int(now - start))") }
        }
        return changes
    }
}

@Test func heatStepsDownInOrderAndCalmBringsItBack() {
    var run = Run()
    #expect(run.go(10) == [])
    #expect(run.go(70, hot: true) == ["noMist 0", "noTexture 20", "lut 40"])
    #expect(run.go(200) == ["noTexture 60", "noMist 120", "full 180"])
}

@Test func slowFramesStepDownAfterASecond() {
    var run = Run()
    #expect(run.go(2, gpu: 14.5) == ["noMist 1", "noTexture 2"])
    #expect(run.go(30, gpu: 13.9) == [])
}

@Test func aLookThatStaysTooSlowIsTriedLessAndLess() {
    var run = Run([.lut])
    #expect(run.go(1, gpu: 20) == ["lut 1"])
    #expect(run.go(60.1) == ["full 60"])
    #expect(run.go(1, gpu: 20) == ["lut 0"])        // two calm frames are still in the average
    #expect(run.go(119) == [])
    #expect(run.go(2) == ["full 1"])
    // This time it holds, so the next return takes a minute again.
    #expect(run.go(70) == [])
    #expect(run.go(3, gpu: 20) == ["lut 1"])
    #expect(run.go(61) == ["full 61"])
}

@Test func onlyStepsThatChangeTheLookCount() {
    var run = Run([.lut])
    #expect(run.go(30, hot: true) == ["lut 0"])
    run.governor.use([])
    #expect(run.governor.step == .full)
    #expect(run.go(30, hot: true) == [])
    // The phone is still hot, whatever was shown in between.
    run.governor.use([.noTexture, .lut])
    #expect(run.governor.step == .lut)
    run.governor.use([])
    _ = run.go(121)
    run.governor.use([.noTexture, .lut])
    #expect(run.governor.step == .full)
}

@Test func aNewLookStaysAsSimple() {
    var run = Run()
    _ = run.go(1, hot: true)
    run.governor.use([.noMist, .noTexture, .lut])
    #expect(run.governor.step == .noMist)
    run.governor.refuse(backTo: .full, now: run.now)
    #expect(run.governor.step == .full)
}

@Test func aPhotoGlowsAndGrainsLikeThePreview() {
    #expect(LiveLookMath.photoGrain(scale: 1) == 1 && LiveLookMath.photoGrain(scale: 4) == 1.7)
    // Close to 960 on the long side in a whole number of steps, and never empty.
    for (width, height, wanted) in [(8064, 6048, (1008, 756)), (4032, 3024, (1008, 756)), (3840, 2160, (960, 540)),
                                    (1920, 1080, (960, 540)), (2160, 3840, (540, 960)), (256, 144, (128, 72)), (1, 1, (1, 1))] {
        #expect(LiveLookMath.glowSize(width: width, height: height) == wanted)
    }
}
