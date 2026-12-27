import Foundation

public enum Shutter {
    public static func seconds(angle: Double, fps: Double) -> Double { angle / (360 * fps) }
    public static func angle(seconds: Double, fps: Double) -> Double { seconds * 360 * fps }
}

public enum StorageEstimate {
    /// Bits per pixel per frame. ProRes figures follow Apple's published target rates; RAW and own-Log
    /// HEVC are estimates that the test build replaces with measured numbers.
    public static func bitsPerPixel(_ codec: VideoCodec) -> Double {
        switch codec {
        case .proRes422HQ: 3.55
        case .proRes422: 2.36
        case .proRes422LT: 1.65
        case .proResRAW: 3.8
        case .hevc10: 0.9
        }
    }
    public static func bytesPerSecond(_ mode: VideoMode) -> Double {
        Double(mode.width * mode.height) * mode.rate.value * bitsPerPixel(mode.codec) / 8
    }
    public static func seconds(remainingBytes: Int64, reserveBytes: Int64, mode: VideoMode,
                               measuredBytesPerSecond: Double? = nil) -> Double {
        max(0, Double(remainingBytes - reserveBytes)) / (measuredBytesPerSecond ?? bytesPerSecond(mode))
    }
}

public struct PixelRect: Hashable, Sendable {
    public var x: Int, y: Int, width: Int, height: Int
    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

extension FramingGuide {
    public var aspect: Double? {
        switch self {
        case .none: nil
        case .r16x9: 16.0 / 9
        case .r9x16: 9.0 / 16
        case .r239: 2.39
        case .r4x5: 4.0 / 5
        case .r1x1: 1
        case .r4x3: 4.0 / 3
        }
    }
    /// Largest centred rectangle of this shape, sides rounded down to even numbers.
    public func rect(width: Int, height: Int) -> PixelRect {
        guard let aspect else { return PixelRect(x: 0, y: 0, width: width, height: height) }
        let even = { (value: Double) in Int((value + 1e-9) / 2) * 2 }
        let frame = Double(width) / Double(height)
        let w = aspect >= frame ? width : even(Double(height) * aspect)
        let h = aspect >= frame ? even(Double(width) / aspect) : height
        return PixelRect(x: (width - w) / 2, y: (height - h) / 2, width: w, height: h)
    }
}

/// Non-drop HH:MM:SS:FF counted from recorded frames.
public func timecode(frames: Int, rate: FrameRate) -> String {
    let base = rate.timecodeBase
    let total = frames / base
    return String(format: "%02d:%02d:%02d:%02d", total / 3600, total / 60 % 60, total % 60, frames % base)
}
