import Foundation

/// A small grey picture. Log codes are best, because there a change of exposure is the same number everywhere.
public struct SteadyPicture: Sendable {
    /// Wide enough to find movements of a tenth of a 4K pixel, small enough for every frame.
    public static let width = 480

    public let width: Int
    public let height: Int
    public var values: [Float]

    public init(width: Int, height: Int, values: [Float]) {
        self.width = width
        self.height = height
        self.values = values
    }

    var half: SteadyPicture {
        let width = width / 2, height = height / 2, row = self.width
        let small = [Float](unsafeUninitializedCapacity: width * height) { out, count in
            values.withUnsafeBufferPointer { values in
                for y in 0..<height {
                    for x in 0..<width {
                        let at = y * 2 * row + x * 2
                        out[y * width + x] = (values[at] + values[at + 1] + values[at + row] + values[at + row + 1]) / 4
                    }
                }
            }
            count = width * height
        }
        return SteadyPicture(width: width, height: height, values: small)
    }
}

/// Follows a picture from frame to frame, for exports that hold still. Every frame is compared with one frame of the start,
/// not with the one before, so a shot from a held spot doesn't drift. People who move through it are left out by themselves.
public struct SteadyTracker {
    /// One place of the start picture that has some contrast, and how it changes with each way to move.
    private struct Point {
        var x, y: Float             // in widths, from the middle
        var value: Float
        var slopes: (Float, Float, Float, Float)
    }
    private struct Start {
        var levels: [[Point]]       // from small to large
        var contrast: Float         // how much its points differ
        var motion: SteadyMotion    // of this picture since the first frame

        var canFollow: Bool { (levels.last?.count ?? 0) >= fewest }
    }

    private var start: Start?
    private var last: SteadyPicture?
    private var lastMotion = SteadyMotion.none
    private var missed = 0
    /// How many frames in a row may show nothing before the search starts anew.
    private static let patience = 48
    /// With fewer edges than this, the result is a guess.
    private static let fewest = 60
    /// How often there was nothing to follow: a dark lens, or a jump.
    public private(set) var losses = 0
    /// How often it gave up on what it had followed and began anew on another picture. Nobody knows how far that is away.
    public private(set) var restarts = 0

    public init() {}

    /// Where the picture is since the first frame.
    public mutating func follow(_ picture: SteadyPicture) -> SteadyMotion {
        let levels = Self.levels(of: picture)
        guard let start, start.canFollow else {
            // The first frame, or until now there was only darkness.
            if start != nil { losses += 1 }
            return keep(Self.start(at: levels, motion: lastMotion), picture)
        }
        if let found = Self.compare(start, with: levels, near: lastMotion.after(start.motion.back)) {
            lastMotion = found.after(start.motion)
            // Before too little of the start is left in the picture.
            let isFar = hypot(found.x, found.y) > 0.2 || abs(found.growth - 1) > 0.2
            return keep(isFar ? Self.start(at: levels, motion: lastMotion) : start, picture)
        }
        // The camera has turned away from the start. The last good frame is the next best.
        if let last {
            let next = Self.start(at: Self.levels(of: last), motion: lastMotion)
            if let found = Self.compare(next, with: levels, near: .none) {
                lastMotion = found.after(next.motion)
                return keep(next, picture)
            }
        }
        // A flash, or a hand before the lens. The start may well be there again in a moment.
        losses += 1
        missed += 1
        guard missed > Self.patience else { return lastMotion }
        restarts += 1
        return keep(Self.start(at: levels, motion: lastMotion), picture)
    }

    private mutating func keep(_ start: Start, _ picture: SteadyPicture) -> SteadyMotion {
        self.start = start
        last = picture
        missed = 0
        return lastMotion
    }

    private static func start(at levels: [SteadyPicture], motion: SteadyMotion) -> Start {
        let points = levels.map(Self.points), values = (points.last ?? []).map(\.value).sorted()
        let middle = values.isEmpty ? 0 : values[values.count / 2]
        let contrast = values.map { abs($0 - middle) }.sorted()
        return Start(levels: points, contrast: contrast.isEmpty ? 0 : contrast[contrast.count / 2] * 1.48, motion: motion)
    }

    private static func levels(of picture: SteadyPicture) -> [SteadyPicture] {
        let half = picture.half
        return [half.half, half, picture]
    }

    /// The strongest edge of every small square, so that all parts of the picture have a say.
    private static func points(of picture: SteadyPicture) -> [Point] {
        let side = 4, width = picture.width, height = picture.height
        let scale = Float(width), middleX = Float(width) / 2, middleY = Float(height) / 2
        var points: [Point] = []
        points.reserveCapacity(width * height / (side * side))
        picture.values.withUnsafeBufferPointer { values in
            for top in stride(from: 2, to: height - side - 1, by: side) {
                for left in stride(from: 2, to: width - side - 1, by: side) {
                    var best: (size: Float, at: Int, x: Int, y: Int, across: Float, down: Float) = (0, 0, 0, 0, 0, 0)
                    for y in top..<top + side {
                        for x in left..<left + side {
                            let at = y * width + x
                            let across = (values[at + 1] - values[at - 1]) / 2, down = (values[at + width] - values[at - width]) / 2
                            let size = across * across + down * down
                            if size > best.size { best = (size, at, x, y, across, down) }
                        }
                    }
                    // Less than this is noise.
                    guard best.size > 0.000_004 else { continue }
                    let x = (Float(best.x) + 0.5 - middleX) / scale, y = (Float(best.y) + 0.5 - middleY) / scale
                    let across = best.across * scale, down = best.down * scale
                    points.append(Point(x: x, y: y, value: values[best.at],
                                        slopes: (across * x + down * y, down * x - across * y, across, down)))
                }
            }
        }
        return points
    }

    // MARK: Comparing

    /// Lucas and Kanade's way, the inverse one: the slopes belong to the start and are made once.
    /// nil when the pictures don't show the same.
    private static func compare(_ start: Start, with levels: [SteadyPicture], near guess: SteadyMotion) -> SteadyMotion? {
        var motion = guess, spread: Float = 0.05, misfit: Float = 1, share = 0.0
        for (points, picture) in zip(start.levels, levels) {
            // A soft picture may have too few edges left when it is small.
            guard points.count >= fewest else { continue }
            var bias: Float = 0
            for step in 0..<12 {
                guard let round = Self.round(points, picture, motion, bias: bias, spread: step == 0 ? 1 : spread) else { return nil }
                (spread, misfit) = (max(0.004, round.spread), round.spread)
                bias += round.change[4]
                let change = SteadyMotion(a: 1 + Double(round.change[0]), b: Double(round.change[1]),
                                          x: Double(round.change[2]), y: Double(round.change[3]))
                motion = motion.after(change.back)
                share = round.share
                // Once at the end of a level counts without the outliers, so never stop before the second round.
                if step > 0, abs(change.x) + abs(change.y) + abs(change.a - 1) + abs(change.b) < 0.000_01 { break }
            }
            guard abs(motion.x) < 0.45, abs(motion.y) < 0.45, 0.6...1.6 ~= motion.growth else { return nil }
        }
        // Something plain, like a hand before the lens, fits everywhere and yet shows nothing of the start.
        return share > 0.35 && misfit < start.contrast * 0.5 ? motion : nil
    }

    /// One step of least squares. Places that fit badly count less, those that fit very badly not at all.
    private static func round(_ points: [Point], _ picture: SteadyPicture, _ motion: SteadyMotion, bias: Float,
                              spread: Float) -> (change: [Float], spread: Float, share: Double)? {
        let width = picture.width, height = picture.height, scale = Float(width)
        let a = Float(motion.a), b = Float(motion.b)
        let moveX = Float(motion.x) * scale + Float(width) / 2 - 0.5, moveY = Float(motion.y) * scale + Float(height) / 2 - 0.5
        let limit = spread * 4.7
        var sums = [Double](repeating: 0, count: 30)        // the upper half of 5 x 5, and the right side
        var differences: [Float] = []
        differences.reserveCapacity(points.count)
        var inside = 0, fitting = 0
        picture.values.withUnsafeBufferPointer { values in
            sums.withUnsafeMutableBufferPointer { sums in
                for point in points {
                    let x = (a * point.x - b * point.y) * scale + moveX, y = (b * point.x + a * point.y) * scale + moveY
                    guard x >= 0, y >= 0, x < Float(width - 1), y < Float(height - 1) else { continue }
                    let left = Int(x), top = Int(y), fx = x - Float(left), fy = y - Float(top), at = top * width + left
                    let upper = values[at] + (values[at + 1] - values[at]) * fx
                    let lower = values[at + width] + (values[at + width + 1] - values[at + width]) * fx
                    let difference = upper + (lower - upper) * fy - point.value - bias
                    inside += 1
                    differences.append(abs(difference))
                    guard abs(difference) < limit else { continue }
                    fitting += 1
                    let part = difference / limit, weight = (1 - part * part) * (1 - part * part)
                    let slopes = (point.slopes.0, point.slopes.1, point.slopes.2, point.slopes.3, Float(1))
                    withUnsafeBytes(of: slopes) { raw in
                        let slope = raw.bindMemory(to: Float.self)
                        for row in 0..<5 {
                            let weighted = slope[row] * weight
                            for column in row..<5 { sums[row * 5 + column] += Double(weighted * slope[column]) }
                            sums[25 + row] += Double(weighted * difference)
                        }
                    }
                }
            }
        }
        guard inside * 2 > points.count, fitting >= 40 else { return nil }
        differences.sort()
        guard let change = solve(sums) else { return nil }
        // 1.48 times the middle one is the usual spread of a bell curve.
        return (change, differences[differences.count / 2] * 1.48, Double(fitting) / Double(points.count))
    }

    /// Five equations, by Cholesky. nil when the picture can't tell, for example one with only one straight line in it.
    private static func solve(_ sums: [Double]) -> [Float]? {
        var lower = [Double](repeating: 0, count: 25), answer = [Double](repeating: 0, count: 5)
        for row in 0..<5 {
            for column in 0...row {
                var sum = sums[column * 5 + row]
                for index in 0..<column { sum -= lower[row * 5 + index] * lower[column * 5 + index] }
                if row == column {
                    guard sum > 1e-9 * max(1, sums[row * 6]) else { return nil }
                    lower[row * 6] = sum.squareRoot()
                } else {
                    lower[row * 5 + column] = sum / lower[column * 6]
                }
            }
        }
        for row in 0..<5 {
            var sum = sums[25 + row]
            for index in 0..<row { sum -= lower[row * 5 + index] * answer[index] }
            answer[row] = sum / lower[row * 6]
        }
        for row in (0..<5).reversed() {
            var sum = answer[row]
            for index in row + 1..<5 { sum -= lower[index * 5 + row] * answer[index] }
            answer[row] = sum / lower[row * 6]
        }
        return answer.allSatisfy(\.isFinite) ? answer.map(Float.init) : nil
    }
}
