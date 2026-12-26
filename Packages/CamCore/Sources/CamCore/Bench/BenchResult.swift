import Foundation

/// One measured value of a bench check. Plain numbers and texts, so a new measurement never breaks a reader.
public enum BenchValue: Codable, Hashable, Sendable {
    case number(Double)
    case text(String)

    /// JSON has no infinity, so an odd number becomes a word.
    public init(_ value: Double) {
        self = value.isFinite ? .number(value) : .text(value.isNaN ? "nan" : value > 0 ? "inf" : "-inf")
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Double.self) { self = .number(number) } else {
            self = .text(try container.decode(String.self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .number(let number): try container.encode(number)
        case .text(let text): try container.encode(text)
        }
    }

    public var number: Double? { if case .number(let value) = self { value } else { nil } }
    public var text: String? { if case .text(let value) = self { value } else { nil } }
}

/// What one check of the test bench found, as the report file shows it.
public struct BenchCheckResult: Codable, Hashable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable {
        case passed, failed, skipped
        case unsure         // ran, but something around it went wrong, or the person couldn't tell
    }
    public var id: Int
    public var name: String
    public var status: Status
    public var seconds: Double
    public var values: [String: BenchValue]
    public var errors: [String]
    public var answer: String?          // what the person said
    public init(id: Int, name: String, status: Status, seconds: Double = 0, values: [String: BenchValue] = [:],
                errors: [String] = [], answer: String? = nil) {
        self.id = id
        self.name = name
        self.status = status
        self.seconds = seconds
        self.values = values
        self.errors = errors
        self.answer = answer
    }
}

/// The distances between the frames of a file, in milliseconds.
public struct FrameGaps: Hashable, Sendable {
    public var shortest = 0.0, average = 0.0, longest = 0.0
    /// The largest distance from a whole number of frames. A missing frame alone doesn't count here, it is counted elsewhere.
    public var worstError = 0.0
    /// Where frames are missing, in seconds from the first one. Only the first 20 places.
    public var missingAt: [Double] = []

    /// `times` in any order, because a file may store its frames in another order than it shows them.
    public init(times: [Double], rate: FrameRate) {
        let sorted = times.sorted()
        let gaps = zip(sorted, sorted.dropFirst()).map { ($1 - $0) * 1000 }
        guard let least = gaps.min(), let most = gaps.max() else { return }
        shortest = least
        longest = most
        average = gaps.reduce(0, +) / Double(gaps.count)
        let frame = 1000 / rate.value
        missingAt = zip(sorted, gaps).filter { $1 > 1.5 * frame }.prefix(20).map { $0.0 - sorted[0] }
        worstError = gaps.map { abs($0 - max(1, ($0 / frame).rounded()) * frame) }.max() ?? 0
    }
}

/// What a finished file says about itself, read frame by frame.
public struct TakeReadBack: Codable, Hashable, Sendable {
    public var codec: String            // four characters, "apch"
    public var width: Int
    public var height: Int
    public var frames: Int
    public var gapMinMs: Double
    public var gapAverageMs: Double
    public var gapMaxMs: Double
    public var gapWorstErrorMs: Double
    /// Lost frames right at the start mean a slow start, and not a phone that is too slow.
    public var missingAtSeconds: [Double]
    public var logTransfer: String?     // "AppleLog2"
    public var transfer: String?
    public var matrix: String?          // "ITU_R_2020"
    public var primaries: String?
    public var audio: String?           // "lpcm 48000 24"
    public var bytesPerSecond: Double
    /// Names of the file's metadata. RAW can't be developed rightly without it.
    public var metadata: [String]
    public init(codec: String, width: Int, height: Int, frames: Int, gaps: FrameGaps, logTransfer: String?,
                transfer: String?, matrix: String?, primaries: String?, audio: String?, bytesPerSecond: Double,
                metadata: [String]) {
        self.codec = codec
        self.width = width
        self.height = height
        self.frames = frames
        gapMinMs = gaps.shortest
        gapAverageMs = gaps.average
        gapMaxMs = gaps.longest
        gapWorstErrorMs = gaps.worstError
        missingAtSeconds = gaps.missingAt
        self.logTransfer = logTransfer
        self.transfer = transfer
        self.matrix = matrix
        self.primaries = primaries
        self.audio = audio
        self.bytesPerSecond = bytesPerSecond
        self.metadata = metadata
    }
}

/// One take of the bench: what the recorder counted, and what is in the file.
public struct BenchTake: Codable, Hashable, Sendable {
    public var check: Int
    public var layout: String
    public var wantedSeconds: Double
    public var result: TakeResult
    public var readBack: TakeReadBack?
    public var readBackError: String?
    public var stopToClosedSeconds: Double?
    public var problems: [String]
    public init(check: Int, layout: String, wantedSeconds: Double, result: TakeResult, readBack: TakeReadBack? = nil,
                readBackError: String? = nil, stopToClosedSeconds: Double? = nil, problems: [String] = []) {
        self.check = check
        self.layout = layout
        self.wantedSeconds = wantedSeconds
        self.result = result
        self.readBack = readBack
        self.readBackError = readBackError
        self.stopToClosedSeconds = stopToClosedSeconds
        self.problems = problems
    }
}
