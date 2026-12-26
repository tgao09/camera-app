/// How much of a look the preview draws, from everything to the least.
public enum LookStep: Int, Codable, CaseIterable, Comparable, Sendable {
    case full
    case noMist
    case noTexture      // also without grain and halation
    case lut            // the film engine's look as a LUT

    public static func < (a: LookStep, b: LookStep) -> Bool { a.rawValue < b.rawValue }
}

/// Makes the look simpler while the phone is hot or the GPU is slow, and brings it back when things are calm.
/// All times are seconds on one clock that never goes back.
public struct LookGovernor: Sendable {
    public static let gpuLimit = 14.0           // milliseconds a frame
    public static let calmSeconds = 60.0
    /// How long the phone gets to cool down before the next step.
    public static let heatSeconds = 20.0
    /// A return that failed makes the next one wait twice as long, up to this.
    public static let longestCalm = 960.0
    private static let window = 60, enough = 24

    public private(set) var step = LookStep.full
    /// What the phone needs. `step` is the closest that the current look has to offer.
    private var wanted = LookStep.full
    /// Only steps that change something for this look. Always starts with `.full`.
    private var steps = [LookStep.full]
    private var times: [Double] = []
    private var steppedDownAt = -Double.infinity
    private var steppedUpAt: Double?
    private var calmSince: Double?
    private var calmNeeded = LookGovernor.calmSeconds

    public init() {}

    /// For a new look. It starts as simple as the last one was, because the phone is still as hot.
    public mutating func use(_ steps: [LookStep]) {
        self.steps = [.full] + LookStep.allCases.filter { $0 != .full && steps.contains($0) }
        step = self.steps.last { $0 <= wanted } ?? .full
        times = []
    }

    /// The GPU time of one finished frame.
    public mutating func add(gpuMilliseconds: Double) {
        guard gpuMilliseconds.isFinite, gpuMilliseconds > 0 else { return }
        times.append(gpuMilliseconds)
        if times.count > Self.window { times.removeFirst() }
    }

    /// Forgets the times measured so far, for when something else about the frames changed.
    public mutating func forgetTimes() { times = [] }

    /// Call it for every frame. Moves by one step at most.
    public mutating func update(isHot: Bool, now: Double) {
        let isSlow = times.count >= Self.enough && times.reduce(0, +) / Double(times.count) > Self.gpuLimit
        guard isHot || isSlow else {
            let since = calmSince ?? now
            calmSince = since
            if let up = steppedUpAt, now - up >= Self.calmSeconds {
                steppedUpAt = nil               // the return held
                calmNeeded = Self.calmSeconds
            }
            guard now - since >= calmNeeded, wanted > .full else { return }
            calmSince = now
            if let previous = steps.last(where: { $0 < step }) {
                move(to: previous)
                steppedUpAt = now
            } else {
                // This look has nothing to give back, but the next one may.
                wanted = LookStep(rawValue: wanted.rawValue - 1) ?? .full
            }
            return
        }
        calmSince = nil
        // The times are measured again after each step, so only heat needs a pause.
        guard isSlow || now - steppedDownAt >= Self.heatSeconds else { return }
        if steppedUpAt != nil {
            steppedUpAt = nil
            calmNeeded = min(calmNeeded * 2, Self.longestCalm)
        }
        guard let next = steps.first(where: { $0 > step }) else { return }
        move(to: next)
        steppedDownAt = now
    }

    /// The step couldn't be drawn, so the picture stays at `old`. The next try comes later.
    public mutating func refuse(backTo old: LookStep, now: Double) {
        step = old
        wanted = old
        times = []
        steppedDownAt = now
        steppedUpAt = nil
        calmSince = nil
        calmNeeded = min(calmNeeded * 2, Self.longestCalm)
    }

    private mutating func move(to new: LookStep) {
        step = new
        wanted = new
        times = []
    }
}
