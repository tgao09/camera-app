import Foundation

extension VideoMode {
    /// A look can only go into the file where the camera delivers its Log 2 picture. RAW stays RAW.
    public var canBakeLook: Bool { source == .log2 || source == .log2OpenGate }
}

extension Look {
    /// Mist, halation, grain and the film engine are left out of the preview when the phone gets hot. A plain LUT costs
    /// so little that nothing about it changes.
    public var getsSimplerWithHeat: Bool {
        switch kind {
        case .film: true
        case .cube: effects.map { $0.mist > 0 || $0.halation > 0 || $0.grain > 0 } ?? false
        }
    }
}

extension TakePlan {
    /// How wide the pictures in the file are. A baked take is a finished picture, so it is stretched for good.
    public var fileWidth: Int { bakesLook ? Anamorphic.width(mode.width, stretchedBy: desqueeze) : mode.width }

    /// How much a player has to stretch the file. 1 = not at all.
    public var playerStretch: Double { bakesLook ? 1 : desqueeze }

    /// Whether heat ends this take. A baked look can't get simpler halfway, so the take ends where the preview would step down.
    public func isTooHot(at level: ThermalLevel) -> Bool {
        mode.isTooHot(at: level) || (level == .serious && bakesLook && look?.getsSimplerWithHeat == true)
    }

    /// What to say when the app couldn't draw this take fast enough.
    public var tooSlowNote: String {
        bakesLook ? "This look is too much for the phone in this mode, so the take was stopped. It’s saved." : TakeResult.tooSlowNote
    }
}

extension StorageEstimate {
    /// For a take with its look in the file. HEVC gets the data rate of a finished copy, ProRes the usual one.
    public static func bakedBytesPerSecond(_ mode: VideoMode, desqueeze: Double) -> Double {
        let width = Anamorphic.width(mode.width, stretchedBy: desqueeze), fps = mode.rate.value
        guard mode.codec == .hevc10 else { return Double(width * mode.height) * fps * bitsPerPixel(mode.codec) / 8 }
        return Double(FinishPreset.hevcBitsPerSecond(width: width, height: mode.height, fps: fps)) / 8
    }
}

/// Watches whether the GPU draws the look of a take fast enough. The recorder can't make the look simpler, so it stops.
public struct LookPace: Hashable, Sendable {
    /// The same share of a frame's time as for our own Log, 30 ms at 24 fps. The preview needs the GPU too.
    public static func limit(_ rate: FrameRate) -> Double { BenchRules.mostDevelopMs * 24 / rate.value }
    private static let window = 60, enough = 24

    private let limit: Double
    private var times: [Double] = []

    public init(rate: FrameRate) { limit = Self.limit(rate) }

    public mutating func add(gpuMilliseconds: Double) {
        guard gpuMilliseconds.isFinite, gpuMilliseconds > 0 else { return }
        times.append(gpuMilliseconds)
        if times.count > Self.window { times.removeFirst() }
    }

    public var average: Double { times.isEmpty ? 0 : times.reduce(0, +) / Double(times.count) }
    public var isTooSlow: Bool { times.count >= Self.enough && average > limit }
}
