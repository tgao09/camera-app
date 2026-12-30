import Foundation
import Testing
@testable import CamCore

/// A scene with edges of many sizes, seen after `motion`. Someone walks through it, and the light changes by `light`.
private func scene(_ motion: SteadyMotion = .none, walker: Double? = nil, light: Float = 0) -> SteadyPicture {
    let width = SteadyPicture.width, height = 270, back = motion.back
    var random = NoiseGenerator(state: 99)
    func next() -> Double { Double(random.next() >> 32) / Double(UInt32.max) }
    let spots = (0..<60).map { _ in (x: next() - 0.5, y: (next() - 0.5) * 0.56, size: 0.01 + next() * 0.05, level: next() - 0.5) }
    var values = [Float](repeating: 0, count: width * height)
    for row in 0..<height {
        for column in 0..<width {
            let seen = (x: (Double(column) + 0.5) / Double(width) - 0.5, y: (Double(row) + 0.5 - Double(height) / 2) / Double(width))
            let place = back.moved(seen)
            var value = 0.4 + 0.02 * sin(place.x * 90) * cos(place.y * 70)
            for spot in spots {
                let far = ((place.x - spot.x) * (place.x - spot.x) + (place.y - spot.y) * (place.y - spot.y)) / (spot.size * spot.size)
                if far < 9 { value += 0.3 * spot.level * exp(-far) }
            }
            if let walker, abs(seen.x - walker) < 0.08 { value = 0.7 + 0.1 * sin(seen.y * 60) }
            values[row * width + column] = Float(value) + light
        }
    }
    return SteadyPicture(width: width, height: height, values: values)
}

@Test func motionsAddUpAndGoBack() {
    let one = SteadyMotion(degrees: 3, growth: 1.1, x: 0.02, y: -0.05), two = SteadyMotion(degrees: -1, growth: 0.95, x: -0.01, y: 0.04)
    let place = (x: 0.3, y: -0.2), both = one.after(two).moved(place), wanted = one.moved(two.moved(place))
    #expect(abs(both.x - wanted.x) < 1e-12 && abs(both.y - wanted.y) < 1e-12)
    let back = one.back.after(one)
    #expect(abs(back.a - 1) < 1e-12 && abs(back.b) < 1e-12 && abs(back.x) < 1e-12 && abs(back.y) < 1e-12)
}

@Test func theTrackerFindsWhereAHandHeldPictureIs() {
    var tracker = SteadyTracker()
    #expect(tracker.follow(scene()) == .none)
    for step in 1...6 {
        let time = Double(step)
        let wanted = SteadyMotion(degrees: 0.8 * sin(time), growth: 1 + 0.01 * sin(time * 2), x: 0.03 * sin(time * 0.7), y: 0.015 * cos(time))
        // Someone walks through, and the exposure drifts.
        let found = tracker.follow(scene(wanted, walker: -0.4 + time * 0.1, light: Float(time) * 0.01))
        for place in [(x: -0.5, y: -0.28), (x: 0.5, y: 0.28), (x: 0, y: 0)] {
            let one = found.moved(place), two = wanted.moved(place)
            // A quarter of a 4K pixel in the middle, a little more at the corners.
            #expect(hypot(one.x - two.x, one.y - two.y) * 3840 < 0.6, "\(step): \(found), wanted \(wanted)")
        }
    }
    #expect(tracker.losses == 0)
}

@Test func aBlackFrameLosesNothing() {
    var tracker = SteadyTracker()
    _ = tracker.follow(scene())
    let before = tracker.follow(scene(SteadyMotion(degrees: 0, growth: 1, x: 0.01, y: 0)))
    let black = SteadyPicture(width: SteadyPicture.width, height: 270, values: [Float](repeating: 0, count: SteadyPicture.width * 270))
    #expect(tracker.follow(black) == before)
    #expect(tracker.losses == 1)
    // The camera has moved on meanwhile, and that still counts from the first frame.
    let after = tracker.follow(scene(SteadyMotion(degrees: 0, growth: 1, x: 0.025, y: 0.01)))
    #expect(abs(after.x - 0.025) < 0.0002 && abs(after.y - 0.01) < 0.0002, "\(after)")

    var late = SteadyTracker()
    #expect(late.follow(black) == .none && late.follow(scene()) == .none)
    #expect(abs(late.follow(scene(SteadyMotion(degrees: 0, growth: 1, x: 0.01, y: 0))).x - 0.01) < 0.0002)
}

@Test func aJumpToAnotherViewIsCounted() {
    var tracker = SteadyTracker()
    let one = scene().half, other = SteadyPicture(width: one.width, height: one.height, values: one.values.reversed())
    _ = tracker.follow(one)
    for _ in 0..<60 { _ = tracker.follow(other) }
    #expect(tracker.restarts == 1)
    #expect(tracker.losses == 49)

    var dark = SteadyTracker()
    let black = SteadyPicture(width: one.width, height: one.height, values: [Float](repeating: 0, count: one.values.count))
    for _ in 0..<60 { _ = dark.follow(black) }
    _ = dark.follow(one)
    #expect(dark.restarts == 0)
}

@Test func aHandHeldShotStandsStillAndShowsNoEdge() {
    let motions = (0..<120).map { index in
        let time = Double(index) / 24
        return SteadyMotion(degrees: 0.4 * sin(time * 2), growth: 1, x: 0.012 * sin(time * 3), y: 0.01 * cos(time * 1.3))
    }
    let height = 2160.0 / 3840, full = SteadyPlan(motions: motions, fps: 24, height: height, crop: (1, height))
    #expect(full.isStill && full.zoom > 1.02 && full.zoom < 1.08, "\(full.zoom)")
    // The same thing of the scene lies under the same place of every exported frame.
    let first = motions[0].back.after(full.frames[0]).moved((x: 0.3, y: 0.1))
    for (motion, frame) in zip(motions, full.frames) {
        let now = motion.back.after(frame).moved((x: 0.3, y: 0.1))
        #expect(hypot(now.x - first.x, now.y - first.y) < 1e-9)
        for (x, y) in [(-0.5, -0.5), (0.5, -0.5), (-0.5, 0.5), (0.5, 0.5)] {
            let corner = frame.moved((x: x, y: y * height))
            #expect(abs(corner.x) < 0.5 && abs(corner.y) < height / 2)
        }
    }
    // What a 2.39:1 crop leaves out above and below is free room.
    #expect(SteadyPlan(motions: motions, fps: 24, height: height, crop: (1, 1 / 2.39)).zoom < full.zoom)
}

@Test func aPanStaysAPanButGetsSmooth() {
    let motions = (0..<240).map { SteadyMotion(degrees: 0, growth: 1, x: Double($0) * 0.004 + ($0.isMultiple(of: 2) ? 0.002 : -0.002), y: 0) }
    let plan = SteadyPlan(motions: motions, fps: 24, height: 0.5625, crop: (1, 0.5625))
    #expect(!plan.isStill && plan.zoom <= SteadyPlan.smoothZoom + 0.01)
    let places = zip(motions, plan.frames).map { $0.back.after($1).x }
    let steps = zip(places.dropFirst(), places).map { $0 - $1 }.dropFirst(60).dropLast(60)
    #expect(steps.allSatisfy { abs($0 + 0.004) < 0.0004 }, "\(steps.prefix(4))")
    #expect(SteadyPlan(motions: [], fps: 24, height: 0.5625, crop: (1, 0.5625)).frames.isEmpty)
    let corner = SteadyPlan.straightened(x: 0.5, y: 0.28, amount: 1), middle = SteadyPlan.straightened(x: 0, y: 0, amount: 1)
    #expect(corner.x < 0.46 && corner.x > 0.44 && middle == (0, 0))
    let still = SteadyPlan(motions: [.none, .none], fps: 24, height: 0.5625, crop: (1, 0.5625))
    #expect(still.zoom == 1 && still.frames == [.none, .none])
}

@Test func anExportSaysWhenItDoesNotHoldStill() throws {
    func plan(_ motions: [SteadyMotion]) -> SteadyPlan { SteadyPlan(motions: motions, fps: 24, height: 0.5625, crop: (1, 0.5625)) }
    let standing = plan([SteadyMotion](repeating: .none, count: 100))
    #expect(standing.problem(losses: 0, restarts: 0) == nil)
    #expect(standing.problem(losses: 5, restarts: 0) == nil)
    #expect(try #require(standing.problem(losses: 6, restarts: 0)).contains("Parts of the take"))
    // The first frame never counts as one with nothing to follow.
    #expect(try #require(standing.problem(losses: 99, restarts: 0)).contains("the picture was"))
    let pan = plan((0..<240).map { SteadyMotion(degrees: 0, growth: 1, x: Double($0) * 0.004 + ($0.isMultiple(of: 2) ? 0.002 : -0.002), y: 0) })
    #expect(try #require(pan.problem(losses: 0, restarts: 0)).contains("smoother"))
    let wild = plan((0..<240).map { SteadyMotion(degrees: 0, growth: 1, x: $0.isMultiple(of: 2) ? 0.4 : -0.4, y: 0) })
    #expect(!wild.isStill && wild.zoom == 1)
    #expect(try #require(wild.problem(losses: 0, restarts: 0)).contains("stayed as it was"))
    #expect(try #require(pan.problem(losses: 40, restarts: 0)).contains("smoother. Parts of the take"))
    // In a long take one jump is a small share of the frames, and still it doesn't stand.
    let long = plan([SteadyMotion](repeating: .none, count: 5000))
    #expect(long.problem(losses: 49, restarts: 0) == nil)
    #expect(long.problem(losses: 49, restarts: 1) != nil)
}

@Test func anExportListFromBeforeTheNoteStaysReadable() throws {
    let old = Data(#"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","folder":"2026-12-27","fileName":"a.mov","title":"A","isInPhotos":true}"#.utf8)
    #expect(try JSONDecoder().decode(FinishedExport.self, from: old).note == nil)
}

@Test func appleSteadiesTheRecordingWithWhatTheFormatHas() {
    // From tony's report of 27 Dec: 4K Log at 24 mm, and 1920 x 1440 at 13 mm.
    let wide = ["off", "standard", "cinematic", "cinematicExtended", "previewOptimized", "cinematicExtendedEnhanced"]
    let small = ["off", "standard", "cinematic", "cinematicExtended"]
    #expect(Steadiness.strong.recordingMode(offered: wide) == "cinematicExtendedEnhanced")
    #expect(Steadiness.strong.recordingMode(offered: small) == "cinematicExtended")
    #expect(Steadiness.standard.recordingMode(offered: small) == "standard")
    #expect(Steadiness.standard.recordingMode(offered: ["off"]) == nil && Steadiness.off.recordingMode(offered: wide) == nil)
    #expect(Steadiness.strong.previewMode(offered: wide) == "previewOptimized" && Steadiness.strong.previewMode(offered: small) == "standard")
    #expect(Steadiness.off.previewMode(offered: wide) == nil)
}

@Test func onlyAppleLogIsSteadied() {
    for source in [VideoMode.Source.log2, .log2OpenGate] { #expect(CaptureMode.video(FormatChoice.standardMode(source)).canBeSteadied) }
    for source in [VideoMode.Source.rawOpenGate, .ownLogOpenGate] { #expect(!CaptureMode.video(FormatChoice.standardMode(source)).canBeSteadied) }
    #expect(!CaptureMode.photo(.proRAW48).canBeSteadied)
}
