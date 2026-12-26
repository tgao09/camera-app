import Foundation

/// The small, slow wander of film in the gate of a projector. Finish.metal moves the picture by `shift`.
/// It is made of a few slow waves and nothing else, so it never jumps, and never gets faster or larger than its limits.
public struct GateWeave: Hashable, Sendable {
    /// Shares of the finished picture's own width and height.
    public static let widthLimit = 0.0012, heightLimit = 0.0008
    /// The picture grows by this much, so that no edge shows. That hides 0.15% on each side, more than either limit.
    public static let zoom = 1.003
    /// In Hz.
    public static let speedLimit = 2.0

    private struct Wave: Hashable, Sendable {
        var speed: Double       // Hz
        var start: Double       // radians
        var share: Double       // all shares of one direction add up to 1
    }

    private let amount: Double
    private let across: [Wave]
    private let upright: [Wave]

    /// nil when nothing moves. One seed always gives the same movement.
    public init?(amount: Double, seed: UInt32) {
        guard amount > 0 else { return nil }        // also false for NaN
        self.amount = min(amount, 1)
        var random = NoiseGenerator(state: UInt64(seed))
        across = Self.waves(&random)
        upright = Self.waves(&random)
    }

    /// Only film looks have a gate.
    public init?(look: Look, seed: UInt32) {
        guard case .film(let film) = look.kind else { return nil }
        self.init(amount: film.gateWeave, seed: seed)
    }

    /// Where the picture is `seconds` after its first frame, as shares of its width and height.
    public func shift(at seconds: Double) -> (x: Double, y: Double) {
        guard seconds.isFinite else { return (0, 0) }
        func sum(_ waves: [Wave]) -> Double {
            waves.reduce(0) { $0 + $1.share * sin(2 * .pi * $1.speed * seconds + $1.start) }
        }
        return (sum(across) * amount * Self.widthLimit, sum(upright) * amount * Self.heightLimit)
    }

    /// Slow waves are the larger ones. Their speeds differ from seed to seed, so the movement doesn't visibly repeat.
    private static func waves(_ random: inout NoiseGenerator) -> [Wave] {
        // Not Swift's own way to a random Double, because another version of it may give other numbers.
        func next(in range: ClosedRange<Double>) -> Double {
            range.lowerBound + (range.upperBound - range.lowerBound) * Double(random.next() >> 32) / Double(UInt32.max)
        }
        return [(0.2...0.4, 0.35), (0.5...0.8, 0.3), (0.9...1.3, 0.2), (1.4...1.9, 0.15)].map { speeds, share in
            Wave(speed: next(in: speeds), start: next(in: 0...(2 * .pi)), share: share)
        }
    }
}
