import Foundation
import Testing
@testable import CamCore

@Test func aDragMovesOneEntryPerNinePoints() {
    #expect(DialMotion.position(10, draggedBy: -9, isFine: false, count: 20) == 11)
    #expect(DialMotion.position(10, draggedBy: 18, isFine: false, count: 20) == 8)
    #expect(DialMotion.position(10, draggedBy: -36, isFine: true, count: 20) == 11)
    #expect(DialMotion.position(10, draggedBy: 900, isFine: false, count: 20) == 0)
    #expect(DialMotion.position(10, draggedBy: -900, isFine: false, count: 20) == 19)
}

@Test func aFlickSlowsDownAndStopsOnAnEntry() throws {
    let glide = DialGlide(from: 3.4, velocity: 40, count: 200)
    #expect(glide.target == 16)
    let early = try #require(glide.position(after: 0.1)), later = try #require(glide.position(after: 0.2))
    let latest = try #require(glide.position(after: 0.3))
    #expect(early > 3.4 && later > early && latest > later)
    #expect(latest - later < later - early)
    #expect(glide.position(after: 5) == nil)
    #expect(DialGlide(from: 3.4, velocity: 400, count: 10).target == 9)
    #expect(DialGlide(from: 3.4, velocity: -400, count: 10).target == 0)
}

@Test func aSlowReleaseRestsOnTheNearestEntry() {
    #expect(DialGlide(from: 3.4, velocity: 2, count: 10).target == 3)
    #expect(DialGlide(from: 3, velocity: 0, count: 10).position(after: 0) == nil)
}

@Test func theLimiterAllowsThirtyASecond() {
    var limiter = SendLimiter(perSecond: 30)
    var sent = 0
    for step in 0..<1000 where limiter.wait(at: Double(step) / 1000) == 0 { sent += 1 }
    #expect(sent <= 30 && sent >= 29)
    var waiting = SendLimiter(perSecond: 30)
    #expect(waiting.wait(at: 5) == 0)
    #expect(abs(waiting.wait(at: 5.01) - (1.0 / 30 - 0.01)) < 1e-9)
}

@Test func dialLabelsNeverOverlap() {
    let lens = LensCapabilities(lens: .wide24, apertureStops: [1.48, 1.8, 2.8, 4], apertureRange: 1.48...4,
                                isoRange: 55...5280, shutterRange: 1.0 / 50_000...1, maxZoomBeforeUpscale: 2,
                                supportsManualFocus: true, videoModes: [], photoModes: [])
    let video = CaptureMode.video(VideoMode(source: .log2, width: 3840, height: 2160, rate: .fps24, codec: .proRes422HQ))
    let width = { (text: String) in Double(text.count) * 8 }
    for scale in [DialScale.iris(lens), .shutter(lens, mode: video), .shutter(lens, mode: .photo(.proRAW48)),
                  .iso(lens), .focus, .whiteBalance, .tint] {
        let chosen = scale.labelledIndices(labels: scale.entries.map(\.label), width: width)
        #expect(chosen.count >= 2 && chosen.first == 0)
        for (left, right) in zip(chosen, chosen.dropFirst()) {
            #expect(Double(right - left) * 9 >= (width(scale.entries[left].label) + width(scale.entries[right].label)) / 2 + 8)
        }
    }
    let shutter = DialScale.shutter(lens, mode: video)
    let half = shutter.entries.firstIndex { $0.label == "180°" }
    #expect(shutter.labelledIndices(first: half, labels: shutter.entries.map(\.label), width: width).contains(half ?? -1))
}

@Test func notesSayWhatTheCameraChanged() {
    let request = ExposureRequest()
    #expect(ExposureResolution(request: request).note == nil)
    #expect(ExposureResolution(request: request, madeAuto: [.iris]).note
        == "This mode can’t lock all three. The iris is on auto.")
    #expect(ExposureResolution(request: request, madeManual: [.iso]).note
        == "This mode can’t mix auto and manual that way. ISO is now manual.")
    #expect(ExposureResolution(request: request, madeManual: [.shutter, .iso], madeAuto: [.iris]).note
        == "This mode can’t mix auto and manual that way. The iris is on auto. The shutter and ISO are now manual.")
    #expect(ExposureResolution(request: request, wasRefused: true).note
        == "The camera can’t use these values together. Nothing changed.")
}
