import Foundation

/// Where each frame of an export is taken from, so that the shot stands still. If the camera went too far for that, the
/// movement is only made smooth.
public struct SteadyPlan: Hashable, Sendable {
    /// More would cost too much sharpness.
    public static let stillZoom = 1.2, smoothZoom = 1.12

    /// Lines near the edges of a wide lens bow outward. At the full setting this takes the picture from this much further in
    /// at a place one width from the middle, so a corner of 16:9 moves by a tenth.
    public static let mostBend = 0.3

    /// Where the lens has put a place that belongs to `x` and `y`, in widths from the middle. It only ever looks further in,
    /// so no edge shows.
    public static func straightened(x: Double, y: Double, amount: Double) -> (x: Double, y: Double) {
        let scale = 1 - mostBend * amount * (x * x + y * y)
        return (x * scale, y * scale)
    }

    /// For every frame: from a place of the exported picture to the place in the recorded one, in widths of the recorded one.
    public private(set) var frames: [SteadyMotion]
    public private(set) var zoom: Double
    public private(set) var isStill: Bool

    /// `motions` come from `SteadyTracker`. `height` is that of the picture in widths, `crop` the exported part of it in
    /// widths. What a crop leaves out is room to move, so a 2.39:1 export needs less zoom.
    public init(motions: [SteadyMotion], fps: Double, height: Double, crop: (width: Double, height: Double)) {
        func needed(_ frames: [SteadyMotion]) -> Double { Self.zoom(for: frames, height: height, crop: crop) }

        let still = Self.corrections(motions, towards: Self.middle(of: motions))
        frames = still
        zoom = needed(still)
        isStill = zoom <= Self.stillZoom
        if !isStill {
            for seconds in [2.0, 1, 0.5, 0.25] {
                frames = Self.corrections(motions, towards: Self.smooth(motions, over: max(1, seconds * fps)))
                zoom = needed(frames)
                if zoom <= Self.smoothZoom { break }
            }
            // A shake too wild even for that: a part of it stays.
            for share in [0.7, 0.4, 0.0] where zoom > Self.smoothZoom {
                let part = frames.map {
                    SteadyMotion(a: 1 + ($0.a - 1) * share, b: $0.b * share, x: $0.x * share, y: $0.y * share)
                }
                if needed(part) <= Self.smoothZoom || share == 0 { (frames, zoom) = (part, needed(part)) }
            }
        }
        // A little more, because the shader looks at the pixels around a place too.
        if zoom > 1 { zoom += 0.002 }
        let shrink = SteadyMotion(a: 1 / zoom, b: 0, x: 0, y: 0)
        frames = frames.map { $0.after(shrink) }
    }

    /// What to tell about an export that was asked to hold still and doesn't, or not all the time. nil = it stands.
    /// `losses` and `restarts` come from `SteadyTracker`.
    public func problem(losses: Int, restarts: Int) -> String? {
        if losses > 0, losses >= frames.count - 1 {
            return "Not held still: the picture was too dark, too plain or covered, so there was nothing to follow."
        }
        // A flash or a hand before the lens for a moment is nothing to talk about.
        let isPatchy = restarts > 0 || Double(losses) > Double(frames.count) * 0.05
        let lost = "Parts of the take couldn’t be followed: too dark, too plain, covered, or moved too fast."
        if isStill { return isPatchy ? "Not held still all the time. " + lost : nil }
        // At 1 not even a part of the smoothing fitted in.
        let moved = zoom <= 1 ? "Not held still: the camera moved too far, so the movement stayed as it was."
            : "Not held still: the camera moved too far, so the movement was only made smoother."
        return isPatchy ? moved + " " + lost : moved
    }

    private static func corrections(_ motions: [SteadyMotion], towards path: [SteadyMotion]) -> [SteadyMotion] {
        zip(motions, path).map { $0.after($1.back) }
    }

    /// One place for all, between the outermost ones.
    private static func middle(of motions: [SteadyMotion]) -> [SteadyMotion] {
        func middle(_ value: (SteadyMotion) -> Double) -> Double {
            let all = motions.map(value)
            return ((all.min() ?? 0) + (all.max() ?? 0)) / 2
        }
        let growth = middle(\.growth), angle = middle(\.angle)
        let one = SteadyMotion(a: growth * cos(angle), b: growth * sin(angle), x: middle(\.x), y: middle(\.y))
        return [SteadyMotion](repeating: motions.isEmpty ? .none : one, count: motions.count)
    }

    /// Each frame becomes a mean of its neighbors, near ones more. `frames` is the width of that bell curve.
    private static func smooth(_ motions: [SteadyMotion], over frames: Double) -> [SteadyMotion] {
        let reach = Int((frames * 2.5).rounded(.up))
        let weights = (0...reach).map { exp(-0.5 * pow(Double($0) / frames, 2)) }
        return motions.indices.map { index in
            // The same reach on both sides, or the ends would run ahead.
            let reach = min(reach, index, motions.count - 1 - index)
            var sum = SteadyMotion(a: 0, b: 0, x: 0, y: 0), total = 0.0
            for away in -reach...reach {
                let motion = motions[index + away], weight = weights[abs(away)]
                sum = SteadyMotion(a: sum.a + motion.a * weight, b: sum.b + motion.b * weight,
                                   x: sum.x + motion.x * weight, y: sum.y + motion.y * weight)
                total += weight
            }
            return SteadyMotion(a: sum.a / total, b: sum.b / total, x: sum.x / total, y: sum.y / total)
        }
    }

    /// The smallest zoom that shows no edge in any frame.
    static func zoom(for frames: [SteadyMotion], height: Double, crop: (width: Double, height: Double)) -> Double {
        var zoom = 1.0
        for frame in frames {
            for (x, y) in [(-0.5, -0.5), (0.5, -0.5), (-0.5, 0.5), (0.5, 0.5)] {
                let corner = (x: x * crop.width, y: y * crop.height), place = frame.moved(corner)
                zoom = max(zoom, abs(place.x - frame.x) / max(0.01, 0.5 - abs(frame.x)),
                           abs(place.y - frame.y) / max(0.01, height / 2 - abs(frame.y)))
            }
        }
        return zoom
    }
}
