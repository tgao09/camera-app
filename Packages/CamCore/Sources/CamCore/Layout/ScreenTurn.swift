import Foundation

/// How the phone is held, and so how far the camera's picture has to turn on the screen and in files.
/// The number is in quarter turns, clockwise. The sensor lies along the long side of the phone.
public enum ScreenTurn: Int, Codable, CaseIterable, Sendable {
    case homeRight = 0      // sideways, home side right: the picture as the sensor sees it
    case upright = 1
    case homeLeft = 2       // sideways, the other way round

    public var degrees: Double { Double(rawValue) * 90 }
    public var isUpright: Bool { self == .upright }

    /// Which way gravity pulls on the screen, from `gravity` as Core Motion gives it: x to the right and y to the top of
    /// the phone held upright.
    private func down(x: Double, y: Double) -> (right: Double, down: Double) {
        switch self {
        case .homeRight: (-y, -x)
        case .upright: (x, -y)
        case .homeLeft: (y, x)
        }
    }

    /// How many degrees a line that is level on the screen has to turn clockwise to be level in the world.
    func tilt(gravityX x: Double, y: Double) -> Double {
        let pull = down(x: x, y: y)
        return atan2(-pull.right, pull.down) * 180 / .pi
    }

    /// The turn that fits how the phone is held now. It stays as it is until the phone is clearly held another way, so the
    /// screen doesn't flip back and forth at 45 degrees, and while the phone lies flat or is upside down.
    public func following(gravityX x: Double, y: Double, z: Double) -> ScreenTurn {
        let along = (x * x + y * y).squareRoot(), all = (along * along + z * z).squareRoot()
        guard all.isFinite, all > 0, along / all > 0.5 else { return self }     // within 30 degrees of flat
        return Self.allCases.first { abs($0.tilt(gravityX: x, y: y)) < 35 } ?? self
    }

    /// The angle for a file. It is what the screen showed, unless the phone is held exactly the other way round. The
    /// screen can't follow there when the phone is upside down. `level` is iOS's own answer.
    public func fileDegrees(level: Double?) -> Double {
        guard let level, level.isFinite else { return degrees }
        let apart = abs((level - degrees).truncatingRemainder(dividingBy: 360))
        return abs(apart - 180) < 1 ? level : degrees
    }

    /// A place on the picture as the screen shows it, 0...1 from its top left, in the camera's own space.
    public func cameraPoint(x: Double, y: Double) -> UnitPoint2 {
        switch self {
        case .homeRight: UnitPoint2(x: x, y: y)
        case .upright: UnitPoint2(x: y, y: 1 - x)
        case .homeLeft: UnitPoint2(x: 1 - x, y: 1 - y)
        }
    }
}
