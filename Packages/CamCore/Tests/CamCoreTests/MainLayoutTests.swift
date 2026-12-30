import CamCore
#if canImport(CoreGraphics)
import CoreGraphics      // on Apple's systems Foundation alone doesn't bring CGRect's members
#endif
import Foundation
import Testing

/// iPhone 18 Pro and Pro Max in landscape, and the smaller phone a Simulator may offer instead.
private let screens = [CGSize(width: 874, height: 402), CGSize(width: 956, height: 440), CGSize(width: 852, height: 393)]
private let aspects = [16.0 / 9, 4.0 / 3, 2.39, 1920.0 / 1440 * 1.33]
private let allInsets = [MainLayout.Insets(left: 62, right: 62, top: 0, bottom: 21),
                         MainLayout.Insets(left: 62, right: 62, top: 20, bottom: 20),
                         MainLayout.Insets(left: 59, right: 0, top: 0, bottom: 21)]

private let uprightInsets = [MainLayout.Insets(left: 0, right: 0, top: 62, bottom: 34),
                             MainLayout.Insets(left: 0, right: 0, top: 20, bottom: 0)]

private func layout(_ size: CGSize, _ insets: MainLayout.Insets, _ aspect: Double) -> MainLayout {
    let area = MainLayout.pictureArea(screen: size, insets: insets)
    let picture = MainLayout.fit(aspect: aspect, in: area.size).offsetBy(dx: area.minX, dy: area.minY)
    return MainLayout(screen: size, insets: insets, picture: picture)
}

private func layouts() -> [MainLayout] {
    let sideways = screens.flatMap { size in
        aspects.flatMap { aspect in allInsets.map { layout(size, $0, aspect) } }
    }
    let upright = screens.flatMap { size in
        aspects.flatMap { aspect in
            uprightInsets.map { layout(CGSize(width: size.height, height: size.width), $0, 1 / aspect) }
        }
    }
    return sideways + upright
}

@Test func nothingOnTheMainScreenOverlaps() {
    for layout in layouts() {
        let places: [(String, CGRect)] = [
            ("info", layout.info), ("lens rail", layout.lensRail), ("handle", layout.handle),
            ("mode switch", layout.modeSwitch), ("record", layout.record), ("looks", layout.looksButton),
            ("library", layout.library), ("clean view", layout.cleanView), ("banner", layout.banner), ("dial", layout.dial), ("legend", layout.legend),
            ("histogram", layout.histogram),
        ]
        for (index, first) in places.enumerated() {
            // The histogram may leave the safe area: it takes no touches, and `theHistogramLeavesThePicture` looks after it.
            if first.0 != "histogram" {
                #expect(layout.safe.insetBy(dx: -0.01, dy: -0.01).contains(first.1), "\(first.0) \(first.1) on \(layout.screen)")
            }
            for second in places.dropFirst(index + 1) {
                #expect(!first.1.intersects(second.1), "\(first.0) and \(second.0) on \(layout.screen)")
            }
        }
        #expect(layout.banner.minY == layout.status.minY)   // only one of them shows
        // The reason may cover the picture, but no control.
        for control in [layout.record, layout.modeSwitch, layout.looksButton, layout.dial, layout.banner, layout.lensRail,
                        layout.histogram] {
            #expect(!layout.blockedReason.intersects(control))
        }
        for control in [layout.lensRail, layout.record, layout.banner] { #expect(!layout.card.intersects(control)) }
        #expect(layout.safe.contains(layout.card))
    }
}

/// Clear of the picture, the round corners of the screen and the Dynamic Island.
@Test func theHistogramLeavesThePicture() {
    let island = 63.0, corner = 62.0
    for size in screens {
        for aspect in [16.0 / 9, 4.0 / 3] {
            for (upright, insets) in [(false, allInsets[0]), (true, uprightInsets[0])] {
                let size = upright ? CGSize(width: size.height, height: size.width) : size
                let layout = layout(size, insets, upright ? 1 / aspect : aspect), histogram = layout.histogram
                #expect(!layout.isOverPicture(histogram), "\(histogram) on \(size)")
                #expect(histogram.width >= 50 && histogram.height >= 40)
                #expect(layout.screen.contains(histogram))
                if upright {
                    #expect(histogram.maxX <= size.width / 2 - island)
                    #expect(hypot(corner - histogram.minX, corner - histogram.minY) <= corner)
                } else {
                    #expect(histogram.minY >= size.height / 2 + island)
                    let below = histogram.maxY - (size.height - corner)
                    #expect(hypot(max(0, corner - histogram.minX), below) <= corner)
                }
            }
        }
    }
}

@Test func touchTargetsAreLargeEnough() {
    for layout in layouts() {
        for place in [layout.info, layout.handle, layout.modeSwitch, layout.record, layout.looksButton, layout.library, layout.cleanView] {
            #expect(place.width >= 44 && place.height >= 44, "\(place) on \(layout.screen)")
        }
        #expect(max(layout.lensRail.width, layout.lensRail.height) / 5 >= 44)
        #expect(layout.dial.width >= (layout.isUpright ? 377 : 440))
        #expect(layout.blockedReason.height >= 100)     // two lines and a button
        #expect(layout.banner(besideDrawer: 328).width >= 200)
    }
}

@Test func onlySomeControlsLieOnThePicture() {
    let size = CGSize(width: 874, height: 402)
    #expect(layout(size, allInsets[0], 16.0 / 9).isOverPicture(layout(size, allInsets[0], 16.0 / 9).record))
    let tall = layout(size, allInsets[0], 4.0 / 3)
    #expect(!tall.isOverPicture(tall.record))
}

@Test func tapsBecomeCameraPoints() throws {
    let picture = MainLayout.fit(aspect: 4.0 / 3, in: CGSize(width: 800, height: 300))
    #expect(picture == CGRect(x: 200, y: 0, width: 400, height: 300))
    let unit = try #require(MainLayout.unitPoint(CGPoint(x: 300, y: 75), in: picture))
    #expect(unit == CGPoint(x: 0.25, y: 0.25))
    #expect(MainLayout.cameraPoint(unit, turn: .homeRight) == UnitPoint2(x: 0.25, y: 0.25))
    #expect(MainLayout.cameraPoint(unit, turn: .homeLeft) == UnitPoint2(x: 0.75, y: 0.75))
    // Upright, the sensor's top left is at the top right of the screen.
    #expect(MainLayout.cameraPoint(CGPoint(x: 1, y: 0), turn: .upright) == UnitPoint2(x: 0, y: 0))
    #expect(MainLayout.cameraPoint(CGPoint(x: 1, y: 1), turn: .upright) == UnitPoint2(x: 1, y: 0))
    #expect(MainLayout.cameraPoint(CGPoint(x: 0, y: 0), turn: .upright) == UnitPoint2(x: 0, y: 1))
    #expect(MainLayout.unitPoint(CGPoint(x: 100, y: 75), in: picture) == nil)
}

@Test func focusSliderStaysClearOfTheControls() {
    for layout in layouts() {
        for x in stride(from: 0.02, through: 0.98, by: 0.08) {
            for y in stride(from: 0.02, through: 0.98, by: 0.08) {
                let centre = CGPoint(x: layout.picture.minX + layout.picture.width * x,
                                     y: layout.picture.minY + layout.picture.height * y)
                let slider = layout.focusSlider(besideBoxAt: centre)
                for control in [layout.lensRail, layout.record, layout.modeSwitch, layout.dial, layout.status, layout.info] {
                    #expect(!slider.intersects(control))
                }
                #expect(slider.height >= 115)
            }
        }
    }
}

@Test func textsOnTheMainScreen() {
    #expect(FrameRate.choices.map(\.label) == ["24", "25", "30", "23.976", "29.97"])
    let log = VideoMode(source: .log2, width: 3840, height: 2160, rate: .fps24, codec: .proRes422HQ)
    #expect(log.shortText == "4K 24 Log 2 HQ")
    var hevc = log
    hevc.codec = .hevc10
    #expect(hevc.shortText == "4K 24 Log 2 HEVC")
    let raw = VideoMode(source: .rawOpenGate, width: 4224, height: 3024, rate: FrameRate.choices[3], codec: .proResRAW)
    #expect(CaptureMode.video(raw).shortText == "4:3 23.976 RAW")
    #expect(CaptureMode.photo(.proRAW48).aspect == 4.0 / 3)
    #expect(TimeLeft(seconds: 400) == TimeLeft(seconds: 419))
    #expect(TimeLeft(seconds: 400)?.text == "6 min left")
    #expect(TimeLeft(seconds: 119)?.level == .low)
    #expect(TimeLeft(seconds: 29)?.text == "29 s left")
    #expect(TimeLeft(seconds: 29)?.level == .almostGone)
    #expect(TimeLeft(seconds: 7_800)?.text == "2 h 10 min left")
    #expect(TimeLeft(seconds: nil) == nil)
}

@Test func lensRailLocks() {
    let log = CaptureMode.video(VideoMode(source: .log2, width: 3840, height: 2160, rate: .fps24, codec: .proRes422HQ))
    let raw = CaptureMode.video(VideoMode(source: .rawOpenGate, width: 4224, height: 3024, rate: .fps24, codec: .proResRAW))
    #expect(lensBlockReason(.mm48, current: .mm24, mode: log, isRecording: true) == nil)
    #expect(lensBlockReason(.mm200, current: .mm100, mode: log, isRecording: true) == nil)
    #expect(lensBlockReason(.mm100, current: .mm24, mode: log, isRecording: true) != nil)
    #expect(lensBlockReason(.mm100, current: .mm24, mode: log, isRecording: false) == nil)
    #expect(lensBlockReason(.mm48, current: .mm24, mode: raw, isRecording: false) != nil)
    #expect(lensBlockReason(.mm200, current: .mm100, mode: .photo(.bayer12), isRecording: false) != nil)
    #expect(lensBlockReason(.mm200, current: .mm100, mode: .photo(.heif48), isRecording: false) == nil)
}
