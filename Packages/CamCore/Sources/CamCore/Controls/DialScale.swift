import Foundation

/// How a value is written on the dial, on its pill and on the Camera Control button.
public enum DialLabel {
    public static func iris(_ fNumber: Double) -> String { "f/" + short(fNumber, decimals: 2) }

    /// `1/48`, or `0.5 s` from about a third of a second on.
    public static func time(seconds: Double) -> String {
        guard seconds > 0, seconds.isFinite else { return "0 s" }
        return seconds < 0.29 ? String(format: "1/%.0f", 1 / seconds) : short(seconds, decimals: 1) + " s"
    }

    /// A live reading comes from a rounded time, so 179.99 counts as 180.
    public static func angle(degrees: Double) -> String {
        short(DialScale.angles.first { abs($0 - degrees) < 0.05 } ?? degrees, decimals: 2) + "°"
    }

    public static func iso(_ value: Double) -> String { short(value, decimals: 0) }

    /// `0.42`, with a third decimal only when there is one.
    public static func focus(_ position: Double) -> String {
        let text = String(format: "%.3f", position)
        return text.hasSuffix("0") ? String(text.dropLast()) : text
    }

    /// `+6`, `0`, `-6`
    public static func tint(_ value: Double) -> String {
        let whole = Int(max(-150, min(150, value)).rounded())
        return whole > 0 ? "+\(whole)" : "\(whole)"
    }

    public static func kelvin(_ value: Double) -> String { short(value, decimals: 0) + "K" }

    private static func short(_ value: Double, decimals: Int) -> String {
        var text = String(format: "%.\(decimals)f", value)
        guard text.contains(".") else { return text }
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}

/// The stops of one dial, in rising order and never empty. Values are in the units of `ExposureRequest`,
/// `FocusRequest` and `WhiteBalanceRequest`, so a shutter entry is in seconds even when its label is an angle.
public struct DialScale: Hashable, Sendable {
    public struct Entry: Hashable, Sendable {
        public var value: Double
        public var label: String
        public var otherLabel: String?      // shutter only: the time for an angle, the angle for a time
        public var isMajor: Bool
    }

    public private(set) var entries: [Entry]
    /// Iris, shutter and ISO are even in stops, focus and white balance in plain numbers.
    private let isInStops: Bool

    /// Third stops, between the lens's own smallest and largest f-number.
    public static func iris(_ lens: LensCapabilities) -> DialScale {
        let range = lens.apertureStops.count == 1 ? lens.apertureStops[0]...lens.apertureStops[0] : lens.apertureRange
        return thirds(fNumbers, wholeStop: 0, in: range) { DialLabel.iris($0) }
    }

    /// The usual angles for video, third-stop speeds for photos.
    public static func shutter(_ lens: LensCapabilities, mode: CaptureMode) -> DialScale {
        switch mode {
        case .video(let video): shutterAngles(in: lens.shutterRange, fps: video.rate.value)
        case .photo: shutterSpeeds(in: lens.shutterRange)
        }
    }

    public static func iso(_ lens: LensCapabilities) -> DialScale {
        thirds(isoValues, wholeStop: 0, in: lens.isoRange) { DialLabel.iso($0) }
    }

    /// 0 near, 1 far.
    public static let focus = DialScale(entries: (0...200).map { step in
        let position = Double(step) / 200
        return Entry(value: position, label: DialLabel.focus(position), isMajor: step % 20 == 0)
    }, isInStops: false)

    public static let whiteBalance = DialScale(entries: stride(from: 2500, through: 10000, by: 100).map { kelvin in
        Entry(value: Double(kelvin), label: DialLabel.kelvin(Double(kelvin)), isMajor: kelvin % 500 == 0)
    }, isInStops: false)

    public static let tint = DialScale(entries: (-50...50).map { step in
        Entry(value: Double(step), label: DialLabel.tint(Double(step)), isMajor: step % 10 == 0)
    }, isInStops: false)

    /// The entry closest to a live reading, so the dial opens where the camera is.
    public func nearestIndex(to value: Double) -> Int {
        guard !value.isNaN else { return 0 }
        let distance = { (entry: Double) in
            isInStops && value > 0 ? abs(log2(entry / value)) : abs(entry - value)
        }
        return entries.indices.min { distance(entries[$0].value) < distance(entries[$1].value) } ?? 0
    }

    // MARK: Making the scales

    private static func shutterAngles(in range: ClosedRange<Double>, fps: Double) -> DialScale {
        let entry = { (degrees: Double) in
            let seconds = Shutter.seconds(angle: degrees, fps: fps)
            return Entry(value: seconds, label: DialLabel.angle(degrees: degrees),
                         otherLabel: DialLabel.time(seconds: seconds), isMajor: majorAngles.contains(degrees))
        }
        // The camera's limits are fractions rounded to its own time scale, so 360° may miss by a hair.
        let entries = angles.map(entry).filter {
            $0.value >= range.lowerBound * 0.999 && $0.value <= range.upperBound * 1.001
        }.map {
            var allowed = $0
            allowed.value = min(range.upperBound, max(range.lowerBound, $0.value))
            return allowed
        }
        if !entries.isEmpty { return DialScale(entries: entries, isInStops: true) }
        let nearest = min(range.upperBound, max(range.lowerBound, Shutter.seconds(angle: 180, fps: fps)))
        return DialScale(entries: [entry(Shutter.angle(seconds: nearest, fps: fps))], isInStops: true)
    }

    private static func shutterSpeeds(in range: ClosedRange<Double>) -> DialScale {
        // 1/1 is the whole stop that the others are counted from.
        thirds(speeds, wholeStop: speeds.firstIndex(of: 1) ?? 0, in: range, otherLabel: {
            DialLabel.angle(degrees: Shutter.angle(seconds: $0, fps: photoPreviewFPS))
        }) { DialLabel.time(seconds: $0) }
    }

    /// The marked values inside `range`, with its true ends as first and last entry. Every third one is major,
    /// counted from `wholeStop`.
    private static func thirds(_ marked: [Double], wholeStop: Int, in range: ClosedRange<Double>,
                               otherLabel: ((Double) -> String)? = nil,
                               label: @escaping (Double) -> String) -> DialScale {
        let entry = { (value: Double, isMajor: Bool) in
            Entry(value: value, label: label(value), otherLabel: otherLabel?(value), isMajor: isMajor)
        }
        let low = range.lowerBound, high = range.upperBound
        var entries = [entry(low, true)]
        // A marked value that is practically one of the ends would only show the same number twice.
        let ends = [label(low), label(high)]
        for (index, value) in marked.enumerated()
        where value > low * 1.01 && value < high / 1.01 && !ends.contains(label(value)) {
            entries.append(entry(value, (index - wholeStop) % 3 == 0))
        }
        if high > low { entries.append(entry(high, true)) }
        return DialScale(entries: entries, isInStops: true)
    }

    // The numbers engraved on lenses and cameras, which aren't exact third stops. Wider than this phone needs.
    private static let fNumbers: [Double] = [1, 1.1, 1.2, 1.4, 1.6, 1.8, 2, 2.2, 2.5, 2.8, 3.2, 3.5, 4, 4.5, 5, 5.6,
                                             6.3, 7.1, 8, 9, 10, 11, 13, 14, 16]
    private static let isoValues: [Double] = [25, 32, 40, 50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800,
                                              1000, 1250, 1600, 2000, 2500, 3200, 4000, 5000, 6400, 8000, 10000, 12800,
                                              16000, 20000, 25600]
    private static let speeds: [Double] = [64000, 51200, 40000, 32000, 25600, 20000, 16000, 12800, 10000, 8000, 6400,
                                           5000, 4000, 3200, 2500, 2000, 1600, 1250, 1000, 800, 640, 500, 400, 320, 250,
                                           200, 160, 125, 100, 80, 60, 50, 40, 30, 25, 20, 15, 13, 10, 8, 6, 5, 4]
        .map { 1 / $0 } + [0.3, 0.4, 0.5, 0.6, 0.8, 1, 1.3, 1.6, 2, 2.5, 3.2, 4, 5, 6, 8, 10, 13, 15, 20, 25, 30]
    fileprivate static let angles: [Double] = [11.25, 22.5, 45, 72, 90, 120, 144, 172.8, 180, 216, 270, 360]
    private static let majorAngles: Set<Double> = [11.25, 22.5, 45, 90, 180, 360]
    private static let photoPreviewFPS = 30.0
}
