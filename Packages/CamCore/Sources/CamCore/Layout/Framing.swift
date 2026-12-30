#if canImport(CoreGraphics)
import CoreGraphics      // on Apple's systems Foundation alone doesn't bring CGRect's members
#endif
import Foundation

extension FramingGuide {
    /// What the drawer offers, in this order.
    public static let choices: [FramingGuide] = [.r4x3, .r16x9, .r239, .r9x16, .r1x1]

    public var label: String {
        switch self {
        case .none: "None"
        case .r16x9: "16:9"
        case .r9x16: "9:16"
        case .r239: "2.39:1"
        case .r4x5: "4:5"
        case .r1x1: "1:1"
        case .r4x3: "4:3"
        }
    }

    /// A guide belongs to the sensor and turns with the phone, as in Apple's Camera: 16:9 is 9:16 on an upright picture.
    /// So files are cropped the same way however the phone was held, and only the name on the screen changes.
    public func label(isUpright: Bool) -> String {
        guard isUpright else { return label }
        return switch self {
        case .r16x9: "9:16"
        case .r9x16: "16:9"
        case .r239: "1:2.39"
        case .r4x5: "5:4"
        case .r4x3: "3:4"
        case .none, .r1x1: label
        }
    }

    /// `rect(width:height:)` for a picture on the screen. It is worked out from the picture as it is shown.
    public func frame(in picture: CGRect, isUpright: Bool = false) -> CGRect {
        guard !isUpright else {
            let sideways = frame(in: CGRect(x: picture.minY, y: picture.minX, width: picture.height, height: picture.width))
            return CGRect(x: sideways.minY, y: sideways.minX, width: sideways.height, height: sideways.width)
        }
        // `rect` counts whole, even pixels. In thousandths of a point that rounding can't be seen.
        let scale = 1000.0
        guard picture.width >= 1, picture.height >= 1, picture.width < 1e6, picture.height < 1e6 else { return picture }
        let rect = rect(width: Int(picture.width * scale), height: Int(picture.height * scale))
        var width = Double(rect.width) / scale, height = Double(rect.height) / scale
        // The picture stands on whole pixels of the screen, so its shape is a little off. Without this, a 16:9 guide
        // on a 16:9 picture would leave a dim hairline.
        if picture.width - width < 1 { width = picture.width }
        if picture.height - height < 1 { height = picture.height }
        return CGRect(x: picture.midX - width / 2, y: picture.midY - height / 2, width: width, height: height)
    }
}

extension [FramingGuide] {
    /// The one that is noted in the take: the first that was switched on.
    public var main: FramingGuide { first ?? .none }

    /// Two at most. A third takes the place of the second, so the main one only changes when it is switched off.
    public mutating func toggle(_ guide: FramingGuide) {
        guard guide != .none else { return }
        if contains(guide) {
            removeAll { $0 == guide }
        } else {
            self = prefix(1) + [guide]
        }
    }
}
