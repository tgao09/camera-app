import Testing
@testable import CamCore

@Test func steadyFramesHaveNoGaps() {
    let rate = FrameRate(frames: 24_000, seconds: 1001)
    var counter = FrameGapCounter(rate: rate)
    // Camera clocks count from the last restart, and their time stamps wobble a little.
    for index in 0..<2400 {
        let wobble = index.isMultiple(of: 2) ? 0.0005 : -0.0005
        let isNew = counter.see(900_000 + Double(index) / rate.value + wobble)
        #expect(isNew)
    }
    #expect(counter.missing == 0)
}

@Test func holesAreCountedAndOldFramesRefused() {
    var counter = FrameGapCounter(rate: .fps24)
    let frames = [0, 1, 3, 4, 8].map { counter.see(Double($0) / 24) }
    #expect(frames.allSatisfy { $0 })
    #expect(counter.missing == 4)
    let again = counter.see(8.0 / 24), older = counter.see(0), nonsense = counter.see(.nan)
    #expect(!again && !older && !nonsense)
    #expect(counter.missing == 4)
}

@Test(arguments: [(0.0, 1920.0, 1080.0), (90, 1080, 1920), (180, 1920, 1080), (270, 1080, 1920), (-90, 1080, 1920),
                  (359, 1920, 1080), (450, 1080, 1920)])
func turnedPictureStartsAtZero(degrees: Double, width: Double, height: Double) {
    let turn = TrackRotation(degrees: degrees, width: 1920, height: 1080)
    let corners = [(0.0, 0.0), (1920, 0), (0, 1080), (1920, 1080)].map { x, y in
        (x: turn.a * x + turn.c * y + turn.tx, y: turn.b * x + turn.d * y + turn.ty)
    }
    #expect(corners.map(\.x).min() == 0 && corners.map(\.y).min() == 0)
    #expect(corners.map(\.x).max() == width && corners.map(\.y).max() == height)
}

@Test func quarterTurnIsClockwise() {
    let turn = TrackRotation(degrees: 90, width: 1920, height: 1080)
    // The top left corner moves to the top right.
    #expect(turn.tx == 1080 && turn.ty == 0)
}
