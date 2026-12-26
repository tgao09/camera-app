import CamCore
import Foundation
import Testing

@Test func weaveStaysInsideItsLimits() throws {
    // The zoom hides more than the picture ever moves.
    let hidden = (1 - 1 / GateWeave.zoom) / 2
    #expect(GateWeave.widthLimit < hidden && GateWeave.heightLimit < hidden)
    let step = 1 / 240.0, fastest = 2 * .pi * GateWeave.speedLimit
    for seed in [0, 1, 7, 999_999_999, UInt32.max] {
        let weave = try #require(GateWeave(amount: 1, seed: seed))
        var last = weave.shift(at: 0), widest = 0.0, highest = 0.0
        for index in 1...(240 * 60) {
            let now = weave.shift(at: Double(index) * step)
            widest = max(widest, abs(now.x))
            highest = max(highest, abs(now.y))
            // A wave below 2 Hz can't be quicker than this.
            #expect(abs(now.x - last.x) <= GateWeave.widthLimit * fastest * step)
            #expect(abs(now.y - last.y) <= GateWeave.heightLimit * fastest * step)
            last = now
        }
        #expect(widest <= GateWeave.widthLimit && widest > GateWeave.widthLimit * 0.6, "\(seed): \(widest)")
        #expect(highest <= GateWeave.heightLimit && highest > GateWeave.heightLimit * 0.6, "\(seed): \(highest)")
    }
}

@Test func weaveIsSlowerThanTwoHertz() throws {
    // How much of each speed is in a minute of movement.
    let weave = try #require(GateWeave(amount: 1, seed: 7)), count = 24 * 60
    let path = (0..<count).map { weave.shift(at: Double($0) / 24).x }
    func strength(_ hertz: Double) -> Double {
        var real = 0.0, imaginary = 0.0
        for (index, value) in path.enumerated() {
            let angle = 2 * .pi * hertz * Double(index) / 24
            // Soft ends, or the cut would look like speeds of its own.
            let window = 0.5 - 0.5 * cos(2 * .pi * Double(index) / Double(count))
            real += value * window * cos(angle)
            imaginary += value * window * sin(angle)
        }
        return (real * real + imaginary * imaginary).squareRoot()
    }
    let slow = stride(from: 0.1, to: 2, by: 0.02).map(strength).max() ?? 0
    let fast = stride(from: 2.1, to: 12, by: 0.05).map(strength).max() ?? 0
    #expect(slow > 0 && fast < slow * 0.001)
}

@Test func weaveBelongsToTheLookAndItsSeed() throws {
    var film = FilmSettings(stockID: "vision250d", printID: "vision2383")
    func look(_ film: FilmSettings) -> Look { Look(id: "film.a", name: "A", kind: .film(film)) }
    #expect(GateWeave(look: look(film), seed: 7) == nil)        // off by default
    film.gateWeave = 0.5
    let half = try #require(GateWeave(look: look(film), seed: 7)), full = try #require(GateWeave(amount: 1, seed: 7))
    #expect(half == GateWeave(look: look(film), seed: 7) && half != GateWeave(look: look(film), seed: 8))
    #expect(abs(half.shift(at: 3).x * 2 - full.shift(at: 3).x) < 1e-12)
    #expect(GateWeave(amount: 9, seed: 7) == full && GateWeave(amount: .nan, seed: 7) == nil && GateWeave(amount: -1, seed: 7) == nil)
    #expect(full.shift(at: .nan) == (0, 0))
    #expect(GateWeave(look: Look(id: "cube.a", name: "A", kind: .cube(file: "a.cube", input: .rec709)), seed: 7) == nil)
}

@Test func anamorphicPicturesGetEvenSizes() {
    #expect(Anamorphic.width(3840, stretchedBy: 1.33) == 5108 && Anamorphic.width(3840, stretchedBy: 1.55) == 5952)
    #expect(Anamorphic.width(4224, stretchedBy: 1.55) == 6548 && Anamorphic.width(1920, stretchedBy: 1) == 1920)
    #expect(Anamorphic.choices.map(Anamorphic.label) == ["1.33x", "1.55x"])
    // The small preview and the copy tell the engine about the same file.
    #expect(Anamorphic.recordedWidth(frame: (3840, 2160), output: (1280, 720)) == 3840)
    #expect(Anamorphic.recordedWidth(frame: (3840, 2160), output: (5108, 2160)) == 5108)
    #expect(abs(Anamorphic.recordedWidth(frame: (3840, 2160), output: (1702, 720)) - 5108) < 4)
    // The guide is meant for the picture as it is seen, so it crops the stretched one.
    let crop = FramingGuide.r239.rect(width: Anamorphic.width(3840, stretchedBy: 1.33), height: 2160)
    #expect(crop.height < 2160 || crop.width < 5108)
    #expect(abs(Double(crop.width) / Double(crop.height) - 2.39) < 0.01)
}

@Test func theTakeNotesItsLens() throws {
    let mode = VideoMode(source: .log2, width: 3840, height: 2160, rate: .fps24, codec: .proRes422HQ)
    var plan = TakePlan(mode: mode, stop: .mm24, fileName: "a.mov", usesProStorage: true, recordsAudio: true)
    #expect(plan.desqueeze == 1 && Anamorphic.squeeze(1) == nil)
    // Takes from before had no such entry, and ordinary ones still don't.
    #expect(!String(decoding: try JSONEncoder().encode(plan), as: UTF8.self).contains("squeeze"))
    plan.squeeze = Anamorphic.squeeze(1.33)
    let back = try JSONDecoder().decode(TakePlan.self, from: JSONEncoder().encode(plan))
    #expect(back == plan && back.desqueeze == 1.33)
    for nonsense in [0, -1, 40, Double.infinity, .nan] {
        plan.squeeze = nonsense
        #expect(plan.desqueeze == 1)
    }
}
