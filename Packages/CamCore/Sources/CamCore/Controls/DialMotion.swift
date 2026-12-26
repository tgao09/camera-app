import Foundation

/// How a finger moves the dial. A position counts entries: 2.5 is halfway between the third and the fourth.
public enum DialMotion {
    public static let pointsPerEntry = 9.0
    /// Two fingers move the scale at a quarter of the speed.
    public static let fineFactor = 0.25

    /// The scale follows the finger under a fixed mark, so a drag to the right goes down in value.
    public static func position(_ position: Double, draggedBy points: Double, isFine: Bool, count: Int) -> Double {
        clamp(position + entries(points: points, isFine: isFine), count: count)
    }

    /// Entries that a drag of `points` passes. Works for speeds too.
    public static func entries(points: Double, isFine: Bool) -> Double {
        -points / pointsPerEntry * (isFine ? fineFactor : 1)
    }

    public static func clamp(_ position: Double, count: Int) -> Double {
        min(Double(max(count - 1, 0)), max(0, position))
    }
}

/// What the dial does after the finger leaves: it slows down and always stops exactly on an entry.
public struct DialGlide: Hashable, Sendable {
    public let start: Double
    public let target: Double
    private let timeConstant: Double

    /// `velocity` is in entries a second.
    public init(from start: Double, velocity: Double, count: Int) {
        let isFlick = abs(velocity) > 8
        self.start = start
        timeConstant = isFlick ? 0.325 : 0.05
        target = DialMotion.clamp((start + (isFlick ? velocity * timeConstant : 0)).rounded(), count: count)
    }

    /// nil once the dial rests on `target`.
    public func position(after seconds: Double) -> Double? {
        let left = (start - target) * exp(-seconds / timeConstant)
        return abs(left) < 0.02 ? nil : target + left
    }
}

/// Spaces requests out. Times are seconds on any steady clock.
public struct SendLimiter: Sendable {
    private let interval: Double
    private var last: Double?

    public init(perSecond: Double) { interval = 1 / perSecond }

    /// 0 means send now, and counts as sent. Anything else is how long to wait before asking again.
    public mutating func wait(at now: Double) -> Double {
        if let last, now - last < interval { return interval - (now - last) }
        last = now
        return 0
    }
}

extension DialScale {
    /// Major entries whose labels fit side by side, chosen once per scale so they don't flicker while it moves.
    /// `first` gets its label before the two ends, and those before the rest.
    /// `labels` are the texts to draw, one per entry, and `width` says how many points each needs.
    public func labelledIndices(first: Int? = nil, labels: [String], width: (String) -> Double) -> [Int] {
        let gap = 8.0
        guard labels.count == entries.count else { return [] }
        let majors = entries.indices.filter { entries[$0].isMajor }
        let order = [first, majors.first, majors.last].compactMap { $0 } + majors
        var chosen: [Int] = []
        for index in order where entries.indices.contains(index) && !chosen.contains(index) {
            let fits = chosen.allSatisfy { other in
                let needed = (width(labels[index]) + width(labels[other])) / 2 + gap
                return Double(abs(index - other)) * DialMotion.pointsPerEntry >= needed
            }
            if fits { chosen.append(index) }
        }
        return chosen.sorted()
    }
}
