import Foundation

/// The measured clip point of one lens, saved in calibration.json.
public struct LensCalibration: Codable, Hashable, Sendable {
    public var lens: Lens
    public var red: ClipCurve
    public var green: ClipCurve
    public var blue: ClipCurve
    public var kelvin: Double          // white balance during the measurement
    public var measuredAt: Date?       // nil = the built-in default, not a measurement
    public var notes: [String]
    public init(lens: Lens, red: ClipCurve, green: ClipCurve, blue: ClipCurve,
                kelvin: Double, measuredAt: Date?, notes: [String] = []) {
        self.lens = lens
        self.red = red
        self.green = green
        self.blue = blue
        self.kelvin = kelvin
        self.measuredAt = measuredAt
        self.notes = notes
    }

    /// Used until tony calibrates. Published tests put the knee at ISO 125, 250 or 400;
    /// 400 gives the lowest clip point, so the default warns early rather than late.
    public static func builtIn(_ lens: Lens) -> LensCalibration {
        let curve = ClipCurve.model(ClipModel(headroomStops: 3.2, kneeISO: 400), rms: 0)
        return LensCalibration(lens: lens, red: curve, green: curve, blue: curve, kelvin: 5600, measuredAt: nil)
    }

    public func thresholds(iso: Double) -> (red: ZebraThresholds, green: ZebraThresholds, blue: ZebraThresholds) {
        (ZebraThresholds(clipCode: red.code(iso: iso)), ZebraThresholds(clipCode: green.code(iso: iso)),
         ZebraThresholds(clipCode: blue.code(iso: iso)))
    }
}
