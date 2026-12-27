import Foundation

extension FrameRate {
    /// "24", "23.976", "29.97".
    public var label: String {
        if seconds == 1 { return "\(frames)" }
        let text = String(format: "%.3f", value)
        return text.hasSuffix("0") ? String(text.dropLast()) : text
    }
    /// What the settings offer.
    public static let choices = [FrameRate(frames: 24), FrameRate(frames: 25), FrameRate(frames: 30),
                                 FrameRate(frames: 24_000, seconds: 1001), FrameRate(frames: 30_000, seconds: 1001)]
}

extension VideoMode.Source {
    public var title: String {
        switch self {
        case .log2: "4K Log 2, 16:9"
        case .log2OpenGate: "Small Log 2, 4:3"
        case .rawOpenGate: "ProRes RAW, 4:3"
        case .ownLogOpenGate: "Full sensor Log 2, 4:3"
        }
    }
}

extension VideoMode {
    /// The line under the timecode: "4K 24 Log 2".
    public var shortText: String {
        let codecNote = switch codec {
        case .hevc10: " HEVC"
        case .proRes422HQ: " HQ"
        case .proRes422LT: " LT"
        case .proRes422, .proResRAW: ""
        }
        return switch source {
        case .log2: "\(height == 2160 ? "4K" : "\(height)p") \(rate.label) Log 2\(codecNote)"
        case .log2OpenGate: "4:3 \(rate.label) Log 2\(codecNote)"
        case .rawOpenGate: "4:3 \(rate.label) RAW"
        case .ownLogOpenGate: "4:3 \(rate.label) Full Log"
        }
    }
}

extension PhotoMode {
    public var title: String {
        switch self {
        case .proRAW48: "48 RAW"
        case .heif48: "48 HEIF"
        case .bayer12: "12 RAW"
        }
    }
}

extension CaptureMode {
    public var isPhoto: Bool { if case .photo = self { true } else { false } }
    public var shortText: String {
        switch self {
        case .video(let mode): mode.shortText
        case .photo(let mode): mode.title
        }
    }
    /// Width by height of the picture before any desqueeze.
    public var aspect: Double {
        switch self {
        case .video(let mode): mode.height > 0 ? Double(mode.width) / Double(mode.height) : 16.0 / 9
        case .photo: 4.0 / 3
        }
    }
}

/// How long the storage lasts, and how worried to look about it.
public struct TimeLeft: Equatable, Sendable {
    public enum Level: Sendable { case plenty, low, almostGone }
    public var text: String
    public var level: Level

    public init?(seconds: Double?) {
        guard let seconds, seconds.isFinite else { return nil }
        let whole = Int(min(max(0, seconds), 359_999))
        text = Self.duration(seconds) + " left"
        level = whole < 30 ? .almostGone : whole < 120 ? .low : .plenty
    }

    /// "45 s", "6 min", "2 h 10 min".
    public static func duration(_ seconds: Double) -> String {
        let whole = seconds.isFinite ? Int(min(max(0, seconds), 359_999)) : 0
        return if whole < 60 { "\(whole) s" }
            else if whole < 3600 { "\(whole / 60) min" }
            else { "\(whole / 3600) h \(whole / 60 % 60) min" }
    }
}

/// Why a button on the lens rail is off, in plain words. nil = it works.
public func lensBlockReason(_ stop: FocalStop, current: FocalStop, mode: CaptureMode?, isRecording: Bool) -> String? {
    if stop == current { return nil }
    if isRecording, stop.lens != current.lens { return "The lens can't change during a take." }
    guard stop.zoomFactor != 1 else { return nil }
    switch mode {
    case .video(let video) where !video.allowsCropStops:
        return "\(stop.rawValue) mm is a crop, and open gate always records the whole sensor."
    case .photo(.bayer12):
        return "\(stop.rawValue) mm is a crop, and 12 RAW always keeps the whole sensor."
    default:
        return nil
    }
}
