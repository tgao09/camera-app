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
    public static let columnWidth = 80.0
    /// Wide enough for the island of every iPhone that has one, with a little air.
    private static let halfIsland = 67.0

    public var screen: CGRect
    public var picture: CGRect
    /// Free of the Dynamic Island, the rounded corners and the home indicator.
    public var safe: CGRect

    public var info: CGRect                 // timecode, format, time left. The pill in it is as wide as its text
    public var lensRail: CGRect             // beside the shutter, standing in landscape and lying upright
    public var handle: CGRect               // opens the drawer
    public var modeSwitch: CGRect
    public var record: CGRect
    public var looksButton: CGRect
    public var library: CGRect
    public var cleanView: CGRect            // hides the controls and brings them back
    public var status: CGRect               // small labels such as "Basic preview"
    public var banner: CGRect               // in the place of the labels while it shows
    public var dial: CGRect                 // value pill, dial, and the looks panel in their place
    public var blockedReason: CGRect
    public var histogram: CGRect            // in the black beside the picture if there is any
    public var legend: CGRect               // of the false colors
    public var card: CGRect                 // no permission, too hot and so on, in place of the dial

    public var isUpright: Bool { screen.height > screen.width }

    /// The part of the screen that the picture is fitted into. Upright it starts under the island and is as tall as a
    /// 9:16 picture, so that nothing moves when the format changes.
    public static func pictureArea(screen size: CGSize, insets: Insets) -> CGRect {
        guard size.height > size.width else { return CGRect(x: 0, y: 0, width: size.width, height: size.height) }
        let top = max(insets.top, 8)
        return CGRect(x: 0, y: top, width: size.width, height: min(size.width * 16 / 9, size.height - top))
    }

    public init(screen size: CGSize, insets: Insets, picture: CGRect) {
        let wideGap = 12.0
        let screen = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        let left = max(insets.left, 8), top = max(insets.top, 8)
        let safe = CGRect(x: left, y: top, width: size.width - left - max(insets.right, 8),
                          height: size.height - top - max(insets.bottom, 21))
        self.screen = screen
        self.picture = picture
        self.safe = safe
        let railLength = Self.touch * Double(FocalStop.allCases.count)
        let dialHeight = 148.0
        let gap: Double

        /// Centred on the screen, and as wide as the narrower side allows.
        func centred(from start: Double, to end: Double, y: Double, height: Double) -> CGRect {
            let half = min(size.width / 2 - start, end - size.width / 2)
            return CGRect(x: size.width / 2 - half, y: y, width: half * 2, height: height)
        }

        if size.height > size.width {
            gap = 8
            // From the bottom up, in the order of Apple's camera.
            let row = safe.maxY - Self.touch
            library = CGRect(x: safe.minX + wideGap, y: row, width: Self.touch, height: Self.touch)
            handle = CGRect(x: safe.maxX - wideGap - Self.touch, y: row, width: Self.touch, height: Self.touch)
            modeSwitch = CGRect(x: safe.midX - 84, y: row, width: 168, height: Self.touch)
            record = CGRect(x: safe.midX - Self.recordSize / 2, y: row - gap - Self.recordSize,
                            width: Self.recordSize, height: Self.recordSize)
            looksButton = CGRect(x: handle.minX, y: record.midY - Self.touch / 2, width: Self.touch, height: Self.touch)
            cleanView = CGRect(x: library.minX, y: looksButton.minY, width: Self.touch, height: Self.touch)
            lensRail = CGRect(x: safe.midX - railLength / 2, y: record.minY - gap - Self.touch, width: railLength, height: Self.touch)
            info = CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: Self.touch)
            status = CGRect(x: safe.minX, y: info.maxY + gap, width: safe.width, height: 28)
            banner = CGRect(x: safe.minX, y: status.minY, width: safe.width, height: Self.touch)
            dial = CGRect(x: safe.minX, y: lensRail.minY - gap - dialHeight, width: safe.width, height: dialHeight)
            blockedReason = CGRect(x: safe.midX - 130, y: dial.minY - gap - 120, width: 260, height: 120)
            card = CGRect(x: safe.midX - 170, y: (banner.maxY + dial.minY) / 2 - 95, width: 340, height: 190)
            legend = CGRect(x: safe.minX, y: banner.maxY + gap, width: 120, height: 112)
            // Left of the island, where iOS has the clock in other apps.
            let earEnd = size.width / 2 - Self.halfIsland
            histogram = insets.top >= 54
                ? CGRect(x: 32, y: 14, width: min(earEnd - 32 - 4, 110), height: 40)
                : CGRect(x: safe.minX, y: legend.maxY + gap, width: 100, height: 60)
            return
        }

        // Three buttons' height stands above the record button, so a low screen gets smaller gaps and not smaller buttons.
        gap = min(8, max(0, (safe.height / 2 - Self.recordSize / 2 - 3 * Self.touch) / 3))
        let columnX = safe.maxX - Self.columnWidth
        func inColumn(_ y: Double, width: Double, height: Double) -> CGRect {
            CGRect(x: columnX + (Self.columnWidth - width) / 2, y: y, width: width, height: height)
        }
        record = inColumn(safe.midY - Self.recordSize / 2, width: Self.recordSize, height: Self.recordSize)
        handle = inColumn(safe.minY, width: Self.touch, height: Self.touch)
        modeSwitch = inColumn(record.minY - gap - 2 * Self.touch, width: Self.columnWidth, height: 2 * Self.touch)
        looksButton = inColumn(record.maxY + gap, width: Self.touch, height: Self.touch)
        library = inColumn(safe.maxY - Self.touch, width: Self.touch, height: Self.touch)
        lensRail = CGRect(x: columnX - 8 - Self.touch, y: safe.midY - railLength / 2, width: Self.touch, height: railLength)
        cleanView = CGRect(x: lensRail.minX, y: safe.minY, width: Self.touch, height: Self.touch)

        let end = lensRail.minX - wideGap
        info = centred(from: safe.minX, to: end, y: safe.minY, height: Self.touch)
        status = centred(from: safe.minX, to: end, y: info.maxY + gap, height: 28)
        banner = CGRect(x: status.minX, y: status.minY, width: status.width, height: Self.touch)
        // Not wider than it needs, so that the corner on its left stays free for the histogram.
        dial = centred(from: max(safe.minX, size.width / 2 - 240), to: end, y: safe.maxY - dialHeight, height: dialHeight)
        blockedReason = CGRect(x: end - 220, y: banner.maxY + gap, width: 220, height: dial.minY - banner.maxY - 2 * gap)
        card = CGRect(x: size.width / 2 - 170, y: banner.maxY + gap, width: 340, height: 190)
        legend = CGRect(x: safe.minX, y: banner.maxY + gap, width: 120, height: 112)

        // The lower left corner. The black bar beside a 16:9 picture is only about 80 points wide, but it is free there:
        // the island ends above it, and 14 and 30 points keep it out of the round corner.
        let bar = picture.minX - 6 - 14
        let isFree = bar >= 50
        let width = isFree ? min(bar, 100) : 100
        histogram = CGRect(x: isFree ? picture.minX - 6 - width : safe.minX, y: size.height - 30 - 72, width: width, height: 72)
    }

    /// The banner while the drawer is open: in the space that is left. Upright there is none, so it lies on the drawer.
    public func banner(besideDrawer width: Double) -> CGRect {
        guard !isUpright else { return banner }
        return CGRect(x: safe.minX, y: banner.minY, width: safe.maxX - width - 12 - safe.minX, height: banner.height)
    }

    /// True when the control sits on the picture and needs something dark behind it. Glass brings its own.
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

    public static func cameraPoint(_ unit: CGPoint, turn: ScreenTurn) -> UnitPoint2 { turn.cameraPoint(x: unit.x, y: unit.y) }

    public static let focusBoxSize = 76.0
    public static let focusSliderSize = CGSize(width: 44, height: 130)

    /// The brightness slider stands beside the focus box, on the side with room, and never on another control.
    public func focusSlider(besideBoxAt centre: CGPoint) -> CGRect {
        let size = Self.focusSliderSize
        let end = isUpright ? safe.maxX : lensRail.minX - 6
        let free = CGRect(x: safe.minX, y: status.maxY + 6, width: end - safe.minX, height: dial.minY - status.maxY - 12)
        let distance = Self.focusBoxSize / 2 + 4
        let right = centre.x + distance
        let x = right + size.width <= free.maxX ? right : centre.x - distance - size.width
        return CGRect(x: min(max(x, free.minX), free.maxX - size.width),
                      y: min(max(centre.y - size.height / 2, free.minY), max(free.minY, free.maxY - size.height)),
                      width: size.width, height: min(size.height, free.height))
    }
}
