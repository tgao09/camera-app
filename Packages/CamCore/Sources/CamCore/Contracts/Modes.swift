import Foundation

public enum Lens: String, Codable, CaseIterable, Sendable {
    case ultraWide13, wide24, tele100
}

/// The five buttons on the lens rail. 48 and 200 are 2x crops of 24 and 100.
public enum FocalStop: Int, Codable, CaseIterable, Sendable {
    case mm13 = 13, mm24 = 24, mm48 = 48, mm100 = 100, mm200 = 200

    public var lens: Lens {
        switch self {
        case .mm13: .ultraWide13
        case .mm24, .mm48: .wide24
        case .mm100, .mm200: .tele100
        }
    }
    public var zoomFactor: Double { self == .mm48 || self == .mm200 ? 2 : 1 }
}

/// `frames` per `seconds`: 24/1, 24000/1001, 25/1, 30000/1001 ...
public struct FrameRate: Codable, Hashable, Sendable {
    public var frames: Int32
    public var seconds: Int32
    public init(frames: Int32, seconds: Int32 = 1) {
        self.frames = frames
        self.seconds = seconds
    }
    public var value: Double { Double(frames) / Double(seconds) }
    /// Whole frames counted per timecode second: 24 for both 24 and 23.976.
    public var timecodeBase: Int { Int(value.rounded()) }
    public static let fps24 = FrameRate(frames: 24)

    /// Ticks a second for a file at this rate. iOS often recommends 600, which rounds the camera's times by up to 1.7 ms.
    /// 24000 holds every rate the app offers exactly, or for the 30s nearly so.
    public func mediaTimeScale(recommended: Int32) -> Int32 {
        guard recommended < 10_000 else { return recommended }
        return frames > 1000 ? frames : frames * 1000
    }
}

public enum VideoCodec: String, Codable, Sendable {
    case proRes422HQ, proRes422, proRes422LT, proResRAW, hevc10
}

public struct VideoMode: Codable, Hashable, Sendable {
    public enum Source: String, Codable, Sendable {
        case log2            // Apple's processed picture, Apple Log 2, 16:9
        case log2OpenGate    // same, 4:3, 1920x1440
        case rawOpenGate     // ProRes RAW, 4224x3024
        case ownLogOpenGate  // our own develop of the Bayer frame, 4224x3024 (v5)
    }
    public var source: Source
    public var width: Int
    public var height: Int
    public var rate: FrameRate
    public var codec: VideoCodec
    public init(source: Source, width: Int, height: Int, rate: FrameRate, codec: VideoCodec) {
        self.source = source
        self.width = width
        self.height = height
        self.rate = rate
        self.codec = codec
    }
    public var isRAW: Bool { source == .rawOpenGate }
    public var isOpenGate: Bool { source != .log2 }
    /// Open gate frames stay at zoom 1.0, so 48 and 200 mm are disabled.
    public var allowsCropStops: Bool { source == .log2 }
}

public enum PhotoMode: String, Codable, CaseIterable, Sendable {
    case proRAW48   // 8064x6048 Apple ProRAW DNG
    case heif48     // 8064x6048 processed HEIF
    case bayer12    // 4032x3024 plain Bayer RAW DNG
}

public enum CaptureMode: Codable, Hashable, Sendable {
    case video(VideoMode)
    case photo(PhotoMode)
}
