import Foundation

/// What bench check 12 measures.
public struct BayerBenchmarkResult: Codable, Hashable, Sendable {
    public struct Heat: Codable, Hashable, Sendable {
        public var seconds: Double         // since the start
        public var level: ThermalLevel
        public init(seconds: Double, level: ThermalLevel) {
            self.seconds = seconds
            self.level = level
        }
    }
    public var seconds = 0.0
    /// Nil when no frame came at all.
    public var secondsToFirstFrame: Double?
    public var developed = 0
    /// Frames that never came, seen as gaps in the frame times.
    public var missingFromCamera = 0
    /// Frames thrown away because three were still being developed.
    public var skippedBusy = 0
    public var failed = 0
    public var gpuMedianMs = 0.0
    public var gpu95thMs = 0.0
    public var heat: [Heat] = []
    /// Part of a full battery, 0 to 1. Nil when the phone doesn't say. iOS may report it in coarse steps.
    public var batteryUsed: Double?
    /// True when Metal couldn't read the camera's memory in place.
    public var copiesInput = false
    /// False when the frames carried no colour values and `speedTest` was used.
    public var hasColourValues = false
    public var lastError: String?
    public init() {}

    /// Frames that missed their slot, for whatever reason.
    public var missed: Int { missingFromCamera + skippedBusy + failed }

    public mutating func setGPUTimes(_ milliseconds: [Double]) {
        gpuMedianMs = Self.percentile(0.5, of: milliseconds)
        gpu95thMs = Self.percentile(0.95, of: milliseconds)
    }

    /// Nearest rank: the smallest value that at least this share of the list doesn't exceed.
    public static func percentile(_ share: Double, of values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let rank = Int((share * Double(values.count)).rounded(.up))
        return values.sorted()[min(max(rank, 1), values.count) - 1]
    }

    /// How many frames are missing between two frame times.
    public static func missing(between earlier: Double, and later: Double, framesPerSecond: Double) -> Int {
        max(0, Int(((later - earlier) * framesPerSecond).rounded()) - 1)
    }
}
