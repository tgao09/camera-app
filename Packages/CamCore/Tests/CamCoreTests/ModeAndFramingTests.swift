@testable import CamCore
#if canImport(CoreGraphics)
import CoreGraphics      // on Apple's systems Foundation alone doesn't bring CGRect's members
#endif
import Foundation
import Testing

private let screen = CGSize(width: 874, height: 402)

@Test func guidesOnThePictureMatchTheCropOfTheFile() {
    for (width, height) in [(3840, 2160), (1920, 1440), (4224, 3024)] {
        let picture = MainLayout.fit(aspect: Double(width) / Double(height), in: screen)
        let scale = picture.width / Double(width)
        for guide in FramingGuide.choices {
            let shown = guide.frame(in: picture), crop = guide.rect(width: width, height: height)
            // Half a point, for the even pixels of the crop and the snap to the edge.
            #expect(abs(shown.minX - picture.minX - Double(crop.x) * scale) < 0.6, "\(guide) in \(width) x \(height)")
            #expect(abs(shown.minY - picture.minY - Double(crop.y) * scale) < 0.6, "\(guide) in \(width) x \(height)")
            #expect(abs(shown.width - Double(crop.width) * scale) < 1.1, "\(guide) in \(width) x \(height)")
            #expect(abs(shown.height - Double(crop.height) * scale) < 1.1, "\(guide) in \(width) x \(height)")
            #expect(picture.insetBy(dx: -0.001, dy: -0.001).contains(shown))
        }
        #expect(FramingGuide.none.frame(in: picture) == picture)
    }
}

@Test func aGuideOfThePicturesOwnShapeLeavesNoHairline() {
    // What `PreviewFit` makes of 16:9 on a screen with 3 pixels per point.
    let picture = CGRect(x: 79.0 + 2 / 3.0, y: 0, width: 714 + 2 / 3.0, height: 402)
    let frame = FramingGuide.r16x9.frame(in: picture)
    #expect(frame.width == picture.width && frame.height == picture.height)
    #expect(FramingGuide.r1x1.frame(in: .zero) == .zero)
    // The same part of the sensor, on a picture that stands upright.
    let upright = FramingGuide.r239.frame(in: CGRect(x: 0, y: 100, width: 300, height: 400), isUpright: true)
    #expect(upright.minY == 100 && upright.height == 400)
    #expect(abs(upright.height / upright.width - 2.39) < 0.01 && abs(upright.midX - 150) < 0.01)
}

@Test func atMostTwoGuidesAndTheFirstIsNoted() {
    var guides: [FramingGuide] = []
    #expect(guides.main == .none)
    guides.toggle(.r16x9)
    guides.toggle(.r9x16)
    #expect(guides == [.r16x9, .r9x16] && guides.main == .r16x9)
    guides.toggle(.r1x1)
    #expect(guides == [.r16x9, .r1x1])
    guides.toggle(.r16x9)
    #expect(guides == [.r1x1] && guides.main == .r1x1)
    guides.toggle(.none)
    guides.toggle(.r1x1)
    #expect(guides.isEmpty)
    #expect(FramingGuide.choices.map(\.label) == ["4:3", "16:9", "2.39:1", "9:16", "1:1"])
    #expect(FramingGuide.choices.map { $0.label(isUpright: true) } == ["3:4", "9:16", "1:2.39", "16:9", "1:1"])
}

private func modes(_ source: VideoMode.Source, _ codec: VideoCodec? = nil) -> [VideoMode] {
    FormatChoice.rates.map { FormatChoice.standardMode(source, rate: $0, codec: codec) }
}

@Test func theModeSheetGroupsByKindAndCodec() throws {
    let offered = modes(.log2) + modes(.log2, .hevc10) + modes(.log2OpenGate) + modes(.rawOpenGate).prefix(2)
    let offers = ModeOffer.list(offered)
    #expect(offers.map(\.title) == ["4K Log 2, 16:9", "4K Log 2, 16:9", "Small Log 2, 4:3, 1920 x 1440",
                                    "ProRes RAW, 4:3, 4224 x 3024"])
    #expect(offers.map(\.id.codec.title) == ["ProRes 422 LT", "HEVC 10-bit", "ProRes 422 LT", "ProRes RAW"])
    #expect(Set(offers.map(\.id)).count == 4)
    #expect(offers.flatMap(\.modes) == offered)
    let raw = try #require(offers.last)
    #expect(raw.mode(at: FrameRate(frames: 25))?.rate == FrameRate(frames: 25))
    // Not offered, so the closest one.
    #expect(raw.mode(at: FrameRate(frames: 30))?.rate == FrameRate(frames: 25))
    #expect(ModeOffer.list([]).isEmpty)
}

@Test func theModeSheetSaysWhatAModeCostsInSpace() {
    let log = FormatChoice.standardMode(.log2, codec: .proRes422HQ), hevc = FormatChoice.standardMode(.log2, codec: .hevc10)
    var storage = ProStorageState(status: .ready, initialBytes: 40_000_000_000, remainingBytes: 40_000_000_000)
    func text(_ mode: VideoMode, measured: Double? = nil, free: Int64? = 100_000_000_000) -> String {
        mode.spaceText(storage: storage, freeDiskBytes: free, measuredBytesPerSecond: measured)
    }
    #expect(text(log) == "5.3 GB a minute, 7 min in the reserved space")
    #expect(text(FormatChoice.standardMode(.rawOpenGate)) == "8.7 GB a minute, 4 min in the reserved space")
    #expect(text(log, measured: 50_000_000) == "3.0 GB a minute, 13 min in the reserved space")
    #expect(text(log, measured: 0) == text(log))
    #expect(text(hevc) == "1.3 GB a minute, 1 h 12 min in the free space")
    #expect(text(hevc, free: 1_000_000_000) == "1.3 GB a minute. There isn't enough free space.")
    #expect(text(hevc, free: nil) == "1.3 GB a minute")
    #expect(text(log, free: nil) == text(log))
    storage = ProStorageState(status: .notConfigured, initialBytes: 0, remainingBytes: 0)
    #expect(text(log) == "5.3 GB a minute. Pro Video Storage isn't set up yet.")
    #expect(text(hevc) == "1.3 GB a minute, 1 h 12 min in the free space")
}
