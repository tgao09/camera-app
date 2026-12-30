#if canImport(CoreGraphics)
import CoreGraphics      // on Apple's systems Foundation alone doesn't bring CGRect's members
#endif
import Foundation

/// Where everything on the main screen goes, in points of the whole screen with (0,0) at the top left.
/// Plain numbers instead of stacks, so that a Linux test can prove that nothing overlaps.
public struct MainLayout: Equatable, Sendable {
    public struct Insets: Equatable, Sendable {
        public var left: Double, right: Double, top: Double, bottom: Double
        public init(left: Double, right: Double, top: Double, bottom: Double) {
            self.left = left
            self.right = right
            self.top = top
            self.bottom = bottom
        }
    }

    public static let touch = 44.0          // smallest touch target
    public static let recordSize = 72.0
    public static let photoStripWidth = 220.0   // three modes side by side
    public static let columnWidth = 104.0   // fits into the side bar of a 4:3 picture

    public var screen: CGRect
    public var picture: CGRect
    /// Free of the Dynamic Island, the rounded corners and the home indicator.
    public var safe: CGRect

    public var info: CGRect                 // timecode, mode, time left
    public var lensRail: CGRect
    public var handle: CGRect               // opens the drawer
    public var modeSwitch: CGRect
    public var photoStrip: CGRect           // above the shutter, only used in photo mode
    public var record: CGRect
    public var looksButton: CGRect
    public var photoThumbnail: CGRect       // only used in photo mode
    public var banner: CGRect
    public var status: CGRect               // small labels such as "Basic preview"
    public var dial: CGRect                 // value pill, dial, and the looks panel in their place
    public var blockedReason: CGRect        // beside the record button
    public var histogram: CGRect            // beside the lens rail, as near to the edge as the buttons allow
    public var legend: CGRect               // of the false colors, beside the histogram
    public var card: CGRect                 // no permission, too hot and so on, in place of the dial

    public init(screen size: CGSize, insets: Insets, picture: CGRect) {
        let wideGap = 12.0
        screen = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        self.picture = picture
        let left = max(insets.left, 8), top = max(insets.top, 8)
        safe = CGRect(x: left, y: top, width: size.width - left - max(insets.right, 8),
                      height: size.height - top - max(insets.bottom, 21))

        // Three buttons stand above the record button, so a low screen gets smaller gaps and not smaller buttons.
        let gap = min(8, max(0, (safe.height / 2 - Self.recordSize / 2 - 3 * Self.touch) / 3))

        info = CGRect(x: safe.minX, y: safe.minY, width: 160, height: 62)
        let railHeight = Self.touch * Double(FocalStop.allCases.count)
        lensRail = CGRect(x: safe.minX, y: max(safe.midY - railHeight / 2, info.maxY + gap),
                          width: Self.touch, height: railHeight)

        let columnX = safe.maxX - Self.columnWidth
        func inColumn(_ y: Double, _ height: Double) -> CGRect {
            CGRect(x: columnX, y: y, width: Self.columnWidth, height: height)
        }
        record = CGRect(x: columnX + (Self.columnWidth - Self.recordSize) / 2, y: safe.midY - Self.recordSize / 2,
                        width: Self.recordSize, height: Self.recordSize)
        photoStrip = CGRect(x: safe.maxX - Self.photoStripWidth, y: record.minY - gap - Self.touch,
                            width: Self.photoStripWidth, height: Self.touch)
        // One place in both modes, so that the switch doesn't move away under the thumb.
        modeSwitch = inColumn(photoStrip.minY - gap - Self.touch, Self.touch)
        handle = CGRect(x: safe.maxX - Self.touch, y: safe.minY, width: Self.touch, height: Self.touch)
        looksButton = inColumn(record.maxY + gap, Self.touch)
        photoThumbnail = inColumn(looksButton.maxY + gap, Self.touch)

        // Centred on the screen, and as wide as the narrower side allows.
        func centred(from start: Double, to end: Double, y: Double, height: Double) -> CGRect {
            let half = min(size.width / 2 - start, end - size.width / 2)
            return CGRect(x: size.width / 2 - half, y: y, width: half * 2, height: height)
        }
        banner = centred(from: info.maxX + wideGap, to: columnX - wideGap, y: safe.minY, height: Self.touch)
        status = centred(from: info.maxX + wideGap, to: columnX - wideGap, y: banner.maxY + gap, height: 28)
        dial = centred(from: lensRail.maxX + wideGap, to: columnX - wideGap, y: safe.maxY - 140, height: 140)
        blockedReason = CGRect(x: columnX - wideGap - 220, y: status.maxY + gap,
                               width: 220, height: dial.minY - status.maxY - 2 * gap)
        // Side by side, because there isn't enough height for both on top of each other.
        histogram = CGRect(x: lensRail.maxX + wideGap, y: status.maxY + gap, width: 200, height: 90)
        legend = CGRect(x: histogram.maxX + 8, y: histogram.minY, width: 120, height: 112)
        card = CGRect(x: size.width / 2 - 170, y: status.maxY + gap, width: 340, height: 190)
    }

    /// The legend while the histogram is off: in its place beside the lens rail.
    public var legendAlone: CGRect { CGRect(origin: histogram.origin, size: legend.size) }

    /// The banner while the drawer is open: in the space that is left.
    public func banner(besideDrawer width: Double) -> CGRect {
        CGRect(x: info.maxX + 12, y: banner.minY, width: safe.maxX - width - 24 - info.maxX, height: banner.height)
    }

    /// True when the control sits on the picture and needs something dark behind it.
    public func isOverPicture(_ control: CGRect) -> Bool { control.intersects(picture) }

    /// The largest centred rectangle of this shape.
    public static func fit(aspect: Double, in size: CGSize) -> CGRect {
        guard aspect > 0, size.width > 0, size.height > 0 else { return .zero }
        let width = min(size.width, size.height * aspect), height = min(size.height, size.width / aspect)
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    /// A place on the picture, 0...1 from its top left as seen on the screen. nil outside the picture.
    public static func unitPoint(_ point: CGPoint, in picture: CGRect) -> CGPoint? {
        guard picture.width > 0, picture.height > 0, picture.contains(point) else { return nil }
        return CGPoint(x: (point.x - picture.minX) / picture.width, y: (point.y - picture.minY) / picture.height)
    }

    /// `homeSideLeft`: the phone is turned the other way round, and the picture is drawn rotated by 180 degrees.
    public static func cameraPoint(_ unit: CGPoint, homeSideLeft: Bool) -> UnitPoint2 {
        homeSideLeft ? UnitPoint2(x: 1 - unit.x, y: 1 - unit.y) : UnitPoint2(x: unit.x, y: unit.y)
    }

    public static let focusBoxSize = 76.0
    public static let focusSliderSize = CGSize(width: 44, height: 130)

    /// The brightness slider stands beside the focus box, on the side with room, and never on another control.
    /// The strip of photo modes reaches further into the picture than the other buttons.
    public func focusSlider(besideBoxAt centre: CGPoint, isPhoto: Bool = false) -> CGRect {
        let size = Self.focusSliderSize
        let free = CGRect(x: lensRail.maxX + 6, y: status.maxY + 6, width: (isPhoto ? photoStrip : modeSwitch).minX - lensRail.maxX - 12,
                          height: dial.minY - status.maxY - 12)
        let distance = Self.focusBoxSize / 2 + 4
        let right = centre.x + distance
        let x = right + size.width <= free.maxX ? right : centre.x - distance - size.width
        return CGRect(x: min(max(x, free.minX), free.maxX - size.width),
                      y: min(max(centre.y - size.height / 2, free.minY), max(free.minY, free.maxY - size.height)),
                      width: size.width, height: min(size.height, free.height))
    }
}
