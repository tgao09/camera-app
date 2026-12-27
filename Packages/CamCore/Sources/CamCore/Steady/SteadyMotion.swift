import Foundation

/// How the picture has moved, turned and grown. It maps a place of the picture it starts from to the place where the same
/// thing is now. Places are counted from the middle, in widths of the picture, so x is -0.5...0.5.
public struct SteadyMotion: Hashable, Sendable {
    /// cosine and sine of the turn, both times the growth.
    public var a: Double
    public var b: Double
    public var x: Double
    public var y: Double

    public static let none = SteadyMotion(a: 1, b: 0, x: 0, y: 0)

    public init(a: Double, b: Double, x: Double, y: Double) {
        self.a = a
        self.b = b
        self.x = x
        self.y = y
    }
    public init(degrees: Double, growth: Double, x: Double, y: Double) {
        let angle = degrees * .pi / 180
        self.init(a: growth * cos(angle), b: growth * sin(angle), x: x, y: y)
    }

    public var growth: Double { hypot(a, b) }
    public var angle: Double { atan2(b, a) }

    public func moved(_ place: (x: Double, y: Double)) -> (x: Double, y: Double) {
        (a * place.x - b * place.y + x, b * place.x + a * place.y + y)
    }

    /// First `other`, then this one.
    public func after(_ other: SteadyMotion) -> SteadyMotion {
        let middle = moved((other.x, other.y))
        return SteadyMotion(a: a * other.a - b * other.b, b: b * other.a + a * other.b, x: middle.x, y: middle.y)
    }

    public var back: SteadyMotion {
        let size = a * a + b * b, a = a / size, b = -b / size
        return SteadyMotion(a: a, b: b, x: -(a * x - b * y), y: -(b * x + a * y))
    }
}
