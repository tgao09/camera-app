import Foundation

/// How often each Log code occurs in the red, green and blue of a frame. The shader in Scopes.metal counts.
public struct CodeHistogram: Equatable, Sendable {
    public static let binCount = 256

    public var red: [UInt32]
    public var green: [UInt32]
    public var blue: [UInt32]

    /// `counts` holds all bins of red, then green, then blue. nil if there are not exactly that many.
    public init?(counts: [UInt32]) {
        let size = Self.binCount
        guard counts.count == size * 3 else { return nil }
        red = Array(counts[0..<size])
        green = Array(counts[size..<size * 2])
        blue = Array(counts[(size * 2)...])
    }

    /// The bin of a Log code. The shader does the same. Some 10-bit codes sit exactly on the edge between two bins,
    /// and the small push keeps them on one side whatever the rounding does.
    public static func bin(ofCode code: Double) -> Int {
        Int(min(max(code * Double(binCount) + 0.01, 0), Double(binCount - 1)))
    }
}

/// The horizontal axis of the histogram: stops from middle grey, all equally wide.
public enum StopAxis {
    public static let stops = -8.0...7.0
    /// Eight columns a stop, each wider than two bins from -3 stops up, so the steps of the codes don't show as a comb.
    public static let columnCount = 120

    /// 0 at the left end, 1 at the right end, and never outside.
    public static func position(ofStops value: Double) -> Double {
        min(max((value - stops.lowerBound) / (stops.upperBound - stops.lowerBound), 0), 1)
    }

    /// Stops from middle grey of a Log code. Codes at or below black give minus infinity.
    public static func stops(ofCode code: Double) -> Double {
        let linear = AppleLog.decode(code)
        return linear > 0 ? log2(linear / 0.18) : -.infinity
    }

    /// The bins of one channel, laid out along the axis. Near black one code covers many columns, and its pixels are
    /// spread evenly over them. Everything darker than the axis is in the first column. The sum stays the same.
    public static func columns(_ bins: [UInt32]) -> [Double] {
        // below[i] is the number of pixels in the bins before i.
        var below = [0.0]
        for count in bins { below.append(below[below.count - 1] + Double(count)) }
        let total = below[bins.count]

        func pixels(belowEdge edge: Int) -> Double {
            if edge == 0 { return 0 }
            if edge == columnCount { return total }
            let value = stops.lowerBound + (stops.upperBound - stops.lowerBound) * Double(edge) / Double(columnCount)
            let place = min(max(AppleLog.encode(0.18 * exp2(value)) * Double(bins.count), 0), Double(bins.count))
            let bin = min(Int(place), bins.count - 1)
            return below[bin] + (place - Double(bin)) * Double(bins[bin])
        }
        return (0..<columnCount).map { pixels(belowEdge: $0 + 1) - pixels(belowEdge: $0) }
    }

    /// The number of pixels that reaches the top of the drawing. The outer columns collect everything beyond them,
    /// so they don't count, and one flat area can't press the rest of the picture to the ground.
    public static func fullHeight(_ channels: [[Double]]) -> Double {
        let tallest = channels.flatMap { $0.dropFirst().dropLast() }.max() ?? 0
        let even = (channels.map { $0.reduce(0, +) }.max() ?? 0) / Double(columnCount)
        return max(min(tallest, even * 8), 1)
    }
}
