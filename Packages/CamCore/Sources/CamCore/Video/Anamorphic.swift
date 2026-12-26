import Foundation

/// An anamorphic lens in front of the phone squeezes the picture sideways. The file stays that way, everything that shows
/// the picture stretches it again.
public enum Anamorphic {
    /// The lenses that the drawer offers, by how much they squeeze. 1 is an ordinary lens.
    public static let choices = [1.33, 1.55]

    /// "1.33x"
    public static func label(_ factor: Double) -> String { String(format: "%.2fx", factor) }

    /// A factor from a file. Anything that no lens does counts as an ordinary one.
    public static func factor(_ stored: Double?) -> Double {
        guard let stored, stored.isFinite, (0.5...2).contains(stored) else { return 1 }
        return stored
    }

    /// What a take notes about its lens. nil = an ordinary one.
    public static func squeeze(_ factor: Double) -> Double? { Self.factor(factor) == 1 ? nil : factor }

    /// How wide the stretched picture is: an even number, because the encoders need one.
    public static func width(_ width: Int, stretchedBy factor: Double) -> Int {
        factor == 1 ? width : Int((Double(width) * factor / 2).rounded()) * 2
    }

    /// How wide the finished file gets, seen from a preview of `output` size: the engine fits its grain to that.
    /// The shape of the output tells how far the frame is stretched.
    public static func recordedWidth(frame: (width: Int, height: Int), output: (width: Int, height: Int)) -> Int {
        guard output.height > 0 else { return frame.width }
        return max(frame.width, Int((Double(frame.height) * Double(output.width) / Double(output.height)).rounded()))
    }
}

extension TakePlan {
    /// How much the finished picture is stretched sideways. 1 = not at all.
    public var desqueeze: Double { Anamorphic.factor(squeeze) }
}
