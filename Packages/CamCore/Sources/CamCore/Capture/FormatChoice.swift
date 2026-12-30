import Foundation

/// Picks camera formats by what they can do, never by their place in the list.
/// The app describes each `AVCaptureDevice.Format` as a `FormatRecord`, and the answer is an index into that list.
public enum FormatChoice {
    public static let rates = [FrameRate.fps24, FrameRate(frames: 25), FrameRate(frames: 30),
                               FrameRate(frames: 24_000, seconds: 1001), FrameRate(frames: 30_000, seconds: 1001)]

    /// The size and codec each kind of video uses by default.
    public static func standardMode(_ source: VideoMode.Source, rate: FrameRate = .fps24,
                                    codec: VideoCodec? = nil) -> VideoMode {
        switch source {
        case .log2: VideoMode(source: source, width: 3840, height: 2160, rate: rate, codec: codec ?? .proRes422LT)
        case .log2OpenGate: VideoMode(source: source, width: 1920, height: 1440, rate: rate, codec: codec ?? .proRes422LT)
        case .rawOpenGate: VideoMode(source: source, width: 4224, height: 3024, rate: rate, codec: codec ?? .proResRAW)
        case .ownLogOpenGate: VideoMode(source: source, width: 4224, height: 3024, rate: rate, codec: codec ?? .hevc10)
        }
    }

    /// The best format for a mode, or nil if this camera has none.
    public static func index(for mode: CaptureMode, in formats: [FormatRecord]) -> Int? {
        let fitting: [Int]
        let fps: Double
        switch mode {
        case .video(let video):
            fps = video.rate.value
            fitting = pixelFormats(for: video).lazy.map { pixelFormat in
                formats.indices.filter { index in
                    let format = formats[index]
                    return format.width == video.width && format.height == video.height
                        && format.pixelFormat == pixelFormat && format.runs(at: fps)
                        && (!video.usesAppleLog || format.colorSpaces.contains("appleLog2"))
                }
            }.first { !$0.isEmpty } ?? []
        case .photo(let photo):
            fps = 30
            let candidates = formats.indices.filter { index in
                let format = formats[index]
                return format.width * 3 == format.height * 4 && ["x420", "420f"].contains(format.pixelFormat)
                    && format.colorSpaces.contains("P3_D65") && format.runs(at: fps)
                    && format.largestPhoto >= photo.leastPixels
            }
            let largest = candidates.map { formats[$0].largestPhoto }.max()
            fitting = candidates.filter { formats[$0].largestPhoto == largest }
        }
        // The slowest format that is fast enough reads the sensor with the least haste. Unbinned uses every pixel.
        return fitting.min { a, b in
            let (a, b) = (formats[a], formats[b])
            if a.maxFPS != b.maxFPS { return a.maxFPS < b.maxFPS }
            if a.binned != b.binned { return !a.binned }
            return a.width > b.width
        }
    }

    /// Of the camera format, best first. The iPhone 18 Pro has Log 2 only in x422 formats, whose frames the video output
    /// also hands out as x420, which is what HEVC takes.
    static func pixelFormats(for mode: VideoMode) -> [String] {
        switch mode.source {
        case .rawOpenGate, .ownLogOpenGate: ["btp2"]
        case .log2, .log2OpenGate: mode.codec == .hevc10 ? ["x420", "x422"] : ["x422"]
        }
    }

    /// Every mode the camera has a format for. Whether our own Log may be shown is up to `OwnLogOffer`.
    public static func videoModes(in formats: [FormatRecord]) -> [VideoMode] {
        let kinds: [(VideoMode.Source, VideoCodec)] = [
            (.log2, .proRes422LT), (.log2, .proRes422HQ), (.log2, .hevc10),
            (.log2OpenGate, .proRes422LT), (.log2OpenGate, .proRes422HQ), (.rawOpenGate, .proResRAW),
            (.ownLogOpenGate, .hevc10), (.ownLogOpenGate, .proRes422HQ),
        ]
        return kinds.flatMap { source, codec in
            rates.map { standardMode(source, rate: $0, codec: codec) }
        }.filter { index(for: .video($0), in: formats) != nil }
    }

    public static func photoModes(in formats: [FormatRecord]) -> [PhotoMode] {
        PhotoMode.allCases.filter { index(for: .photo($0), in: formats) != nil }
    }

    /// `wanted` if it is offered, otherwise the closest: same kind first, then the closest frame rate.
    public static func nearest(to wanted: VideoMode, in modes: [VideoMode]) -> VideoMode? {
        func distance(_ mode: VideoMode) -> Double {
            (mode.source == wanted.source ? 0 : 10_000) + (mode.codec == wanted.codec ? 0 : 1_000)
                + abs(mode.rate.value - wanted.rate.value)
        }
        return modes.contains(wanted) ? wanted : modes.min { distance($0) < distance($1) }
    }

    /// `wanted` if it is offered, otherwise the closest: RAW before a finished picture, full size before small.
    public static func nearest(to wanted: PhotoMode, in modes: [PhotoMode]) -> PhotoMode? {
        let order: [PhotoMode] = switch wanted {
        case .proRAW48: [.proRAW48, .bayer12, .heif48]
        case .heif48: [.heif48, .proRAW48, .bayer12]
        case .bayer12: [.bayer12, .proRAW48, .heif48]
        }
        return order.first(where: modes.contains)
    }

    /// Which of the photo sizes a format offers to ask for, given in pixels: the smallest that is large enough.
    /// So 48 MP modes never end up with 24, and the small RAW doesn't ask for 48.
    public static func photoSizeIndex(for mode: PhotoMode, in pixels: [Int]) -> Int? {
        pixels.indices.filter { pixels[$0] >= mode.leastPixels }.min { pixels[$0] < pixels[$1] }
    }
}

extension VideoMode {
    /// Apple's own picture in Apple Log 2, and not something made from the Bayer frame.
    public var usesAppleLog: Bool { source == .log2 || source == .log2OpenGate }
}

extension PhotoMode {
    /// The smallest "largest photo" a format must offer.
    var leastPixels: Int {
        switch self {
        case .proRAW48, .heif48: 8064 * 6048
        case .bayer12: 4032 * 3024
        }
    }
}

extension FormatRecord {
    func runs(at fps: Double) -> Bool { minFPS <= fps + 0.001 && fps <= maxFPS + 0.001 }

    /// Pixels of the largest entry in `photoSizes`.
    var largestPhoto: Int {
        photoSizes.map { $0.split(separator: "x").compactMap { Int($0) }.reduce(1, *) }.max() ?? 0
    }
}
