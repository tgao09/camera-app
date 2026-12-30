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

private func layouts() -> [MainLayout] {
    screens.flatMap { size in
        aspects.flatMap { aspect in
            allInsets.map { MainLayout(screen: size, insets: $0, picture: MainLayout.fit(aspect: aspect, in: size)) }
        }
    }
}

@Test func nothingOnTheMainScreenOverlaps() {
    for layout in layouts() {
        let places: [(String, CGRect)] = [
            ("info", layout.info), ("lens rail", layout.lensRail), ("handle", layout.handle),
            ("mode switch", layout.modeSwitch), ("photo strip", layout.photoStrip), ("record", layout.record),
            ("looks", layout.looksButton), ("thumbnail", layout.photoThumbnail), ("banner", layout.banner),
            ("status", layout.status), ("dial", layout.dial), ("legend", layout.legend),
            ("histogram", layout.histogram),
        ]
        for (index, first) in places.enumerated() {
            #expect(layout.safe.insetBy(dx: -0.01, dy: -0.01).contains(first.1), "\(first.0) \(first.1) on \(layout.screen)")
            for second in places.dropFirst(index + 1) {
                #expect(!first.1.intersects(second.1), "\(first.0) and \(second.0) on \(layout.screen)")
            }
        }
        // Both start at the lens rail, so the middle of the picture stays free.
        #expect(layout.histogram.minX - layout.lensRail.maxX <= 12)
        #expect(layout.legendAlone.minX == layout.histogram.minX)
        for control in [layout.lensRail, layout.info, layout.status, layout.dial, layout.blockedReason] {
            #expect(!layout.legendAlone.intersects(control))
        }
        // The reason stands beside the button and may cover the picture, but no control.
        for control in [layout.record, layout.modeSwitch, layout.looksButton, layout.dial, layout.banner, layout.lensRail,
                        layout.legend, layout.histogram] {
            #expect(!layout.blockedReason.intersects(control))
        }
        #expect(!layout.card.intersects(layout.lensRail) && !layout.card.intersects(layout.record))
        #expect(layout.safe.contains(layout.card) && !layout.card.intersects(layout.status))
    }
}

@Test func touchTargetsAreLargeEnough() {
    for layout in layouts() {
        for place in [layout.info, layout.handle, layout.modeSwitch, layout.photoStrip, layout.record,
                      layout.looksButton, layout.photoThumbnail] {
            #expect(place.width >= 44 && place.height >= 44, "\(place) on \(layout.screen)")
        }
        #expect(layout.lensRail.height / 5 >= 44)
        #expect(layout.dial.width >= 440)
        #expect(layout.blockedReason.height >= 100)     // two lines and a button
        #expect(layout.banner(besideDrawer: 312).width >= 200)
    }
}

@Test func controlsNeedABackingOnlyOverThePicture() {
    let size = CGSize(width: 874, height: 402)
    let insets = MainLayout.Insets(left: 62, right: 62, top: 0, bottom: 21)
    let wide = MainLayout(screen: size, insets: insets, picture: MainLayout.fit(aspect: 16.0 / 9, in: size))
    #expect(wide.isOverPicture(wide.record))
    let tall = MainLayout(screen: size, insets: insets, picture: MainLayout.fit(aspect: 4.0 / 3, in: size))
    #expect(!tall.isOverPicture(tall.record))
    #expect(!tall.isOverPicture(tall.lensRail))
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
                #expect(slider.height >= 120)
                let photoSlider = layout.focusSlider(besideBoxAt: centre, isPhoto: true)
                #expect(!photoSlider.intersects(layout.photoStrip) && !photoSlider.intersects(layout.lensRail))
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
