import Foundation

/// How far the phone is turned away from level, worked out from the direction of gravity.
public struct HorizonLevel: Equatable, Sendable {
    /// Turn a line that is level on the screen clockwise by this much, and it is level in the world.
    public var degrees: Double
    public var isLevel: Bool { abs(degrees) <= 0.5 }

    /// Gravity as Core Motion gives it: x to the right and y to the top of the phone held upright, z out of the
    /// screen, 1 in total. `turn` is how the screen shows the picture.
    /// nil while the phone points almost straight up or down, because then no direction on the screen is level.
    public init?(gravityX x: Double, y: Double, z: Double, turn: ScreenTurn) {
        let along = (x * x + y * y).squareRoot(), all = (along * along + z * z).squareRoot()
        guard all.isFinite, all > 0, along / all > 0.26 else { return nil }      // within 15 degrees of straight
        degrees = turn.tilt(gravityX: x, y: y)
    }
}
