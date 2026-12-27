import Foundation

/// What counts as a pass on the test bench. `scripts/read_report.py` checks a report against the same numbers.
public enum BenchRules {
    public static let mostGapErrorMs = 1.0
    /// iOS writes its own recordings with 600 ticks a second, so their times are rounded by up to 1.7 ms.
    public static let mostMovieFileGapErrorMs = 1.7
    public static let mostCloseSeconds = 10.0
    public static let mostPreviewMs = 12.0
    /// Of 24 frames each second.
    public static let leastPreviewShare = 23.0 / 24
    public static let mostDevelopMs = 30.0
    public static let mostExposureError = 0.05

    /// One frame in 20 seconds may be missing, and one in a shorter take.
    public static func allowedDrops(seconds: Double) -> Int { max(1, Int(seconds / 20)) }

    /// In plain words. Empty = the take is as good as it should be.
    /// `endReason` is how the take was meant to end: "user", or "interrupted" when the phone was locked on purpose.
    public static func problems(of take: BenchTake, endReason: String = "user") -> [String] {
        let result = take.result, mode = result.plan.mode
        var problems: [String] = []
        if result.endReason != endReason { problems.append("The take ended early: \(result.endReason).") }
        if result.failedAppends > 0 { problems.append("\(result.failedAppends) frames couldn't be written.") }
        if result.droppedFrames > allowedDrops(seconds: result.durationSeconds) {
            problems.append("\(result.droppedFrames) frames are missing.")
        }
        // iOS may start its own recordings a moment late, and the time is counted from the request.
        if result.videoFrames == 0 || Double(result.videoFrames) < (take.wantedSeconds * 0.9 - 1) * mode.rate.value {
            problems.append("The take has only \(result.videoFrames) frames.")
        }
        if let seconds = take.stopToClosedSeconds, seconds > mostCloseSeconds {
            problems.append("Closing the file took \(rounded(seconds)) seconds.")
        }
        guard let file = take.readBack else {
            problems.append("The file couldn't be read back: \(take.readBackError ?? "no reason").")
            return problems
        }
        // iOS doesn't count the frames of its own recordings, so that number is an estimate and may be one off.
        if abs(file.frames - result.videoFrames) > 1 {
            problems.append("The file has \(file.frames) frames instead of \(result.videoFrames).")
        }
        if file.width != mode.width || file.height != mode.height {
            problems.append("The picture is \(file.width)x\(file.height) instead of \(mode.width)x\(mode.height).")
        }
        if !codecs(for: mode.codec).contains(file.codec) { problems.append("The file is \(file.codec).") }
        if file.gapWorstErrorMs > (take.layout == "movieFile" ? mostMovieFileGapErrorMs : mostGapErrorMs) {
            problems.append("The frames are up to \(rounded(file.gapWorstErrorMs)) ms off their time.")
        }
        if !mode.isRAW, file.logTransfer != "AppleLog2" || file.matrix != "ITU_R_2020" {
            problems.append("The color tags are \(file.logTransfer ?? "none") and \(file.matrix ?? "none").")
        }
        if mode.isRAW, file.metadata.isEmpty { problems.append("The file has no metadata, which developing RAW needs.") }
        return problems
    }

    public static func codecs(for codec: VideoCodec) -> [String] {
        switch codec {
        case .proRes422HQ: ["apch"]
        case .proRes422: ["apcn"]
        case .proRes422LT: ["apcs"]
        case .proResRAW: ["aprn", "aprh"]
        case .hevc10: ["hvc1", "hev1"]
        }
    }

    /// Whether a value read back is close enough to the wanted one.
    public static func isClose(_ value: Double, to wanted: Double, within share: Double = mostExposureError) -> Bool {
        abs(value - wanted) <= abs(wanted) * share
    }

    private static func rounded(_ value: Double) -> String { String(format: "%.1f", value) }
}

/// How one way of connecting the camera did in one mode.
public struct LayoutTrial: Codable, Hashable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        case works
        case flawed         // recorded, but not as well as it should
        case broken         // this way of recording doesn't work here
    }
    public var check: Int
    public var mode: VideoMode
    public var layout: String
    public var outcome: Outcome
    public init(check: Int, mode: VideoMode, layout: String, outcome: Outcome) {
        self.check = check
        self.mode = mode
        self.layout = layout
        self.outcome = outcome
    }

    /// nil when the take says nothing about the layout: heat, a call, the storage or the microphone were in the way.
    /// `unrelated` are the reasons of that kind which the recorder gives.
    public init?(_ take: BenchTake, unrelated: [String]) {
        let result = take.result
        let outcome: Outcome
        if take.problems.isEmpty {
            outcome = .works
        } else if result.endReason.hasPrefix("error") {
            if unrelated.contains(result.endReason) { return nil }
            outcome = .broken
        } else if result.endReason != "user" {
            return nil
        } else {
            outcome = result.droppedFrames * 50 > result.videoFrames || result.failedAppends > 0 ? .broken : .flawed
        }
        self.init(check: take.check, mode: result.plan.mode, layout: take.layout, outcome: outcome)
    }
}

/// What the app should remember about a layout after the bench.
public struct LayoutVerdict: Hashable, Sendable {
    public var mode: VideoMode
    public var layout: String
    public var works: Bool

    /// The newest trial of each layout counts. A broken one is only switched off when another one is proven for the
    /// same mode. Without that, the app keeps choosing by itself. A flawed one stays: a few lost frames are better
    /// than no looks and zebras.
    public static func list(_ trials: [LayoutTrial]) -> [LayoutVerdict] {
        var newest: [LayoutTrial] = []
        for trial in trials {
            newest.removeAll { $0.mode == trial.mode && $0.layout == trial.layout }
            newest.append(trial)
        }
        return newest.compactMap { trial in
            switch trial.outcome {
            case .works: return LayoutVerdict(mode: trial.mode, layout: trial.layout, works: true)
            case .flawed: return nil
            case .broken:
                let hasOther = newest.contains { $0.mode == trial.mode && $0.outcome == .works }
                return hasOther ? LayoutVerdict(mode: trial.mode, layout: trial.layout, works: false) : nil
            }
        }
    }
}
