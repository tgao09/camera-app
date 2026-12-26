import Foundation

/// The exposure from one moment of a take on, until the next entry.
public struct ExposureEntry: Codable, Hashable, Sendable {
    public var ptsSeconds: Double
    public var iso: Double
    public var shutterSeconds: Double
    public var aperture: Double
    public init(ptsSeconds: Double, iso: Double, shutterSeconds: Double, aperture: Double) {
        self.ptsSeconds = ptsSeconds
        self.iso = iso
        self.shutterSeconds = shutterSeconds
        self.aperture = aperture
    }
}

extension [ExposureEntry] {
    /// Call it for every recorded frame. Adds an entry for the first one and whenever a value changed.
    public mutating func note(_ frame: FrameInfo) {
        if let last, last.iso == frame.iso, last.shutterSeconds == frame.shutterSeconds,
           last.aperture == frame.aperture { return }
        append(ExposureEntry(ptsSeconds: frame.ptsSeconds, iso: frame.iso, shutterSeconds: frame.shutterSeconds,
                             aperture: frame.aperture))
    }
}

/// The JSON file beside each take. It is written when the take starts and again when it ends, so a crash
/// leaves one without a `result`.
public struct TakeSidecar: Codable, Hashable, Sendable {
    public struct WhiteBalance: Codable, Hashable, Sendable {
        public var request: WhiteBalanceRequest
        public var kelvin: Double       // what the camera reported at the start
        public var tint: Double
        public init(request: WhiteBalanceRequest, kelvin: Double, tint: Double) {
            self.request = request
            self.kelvin = kelvin
            self.tint = tint
        }
    }

    public static let currentVersion = 1

    public var version = TakeSidecar.currentVersion
    public var plan: TakePlan
    public var startedAt: Date
    public var result: TakeResult?      // nil = the take is running, or the app died during it
    public var appBuild: String
    public var phoneModel: String       // "iPhone19,2"
    public var iosVersion: String
    public var calibration: LensCalibration?
    public var whiteBalance: WhiteBalance
    public var exposures: [ExposureEntry]

    public init(plan: TakePlan, startedAt: Date, result: TakeResult? = nil, appBuild: String, phoneModel: String,
                iosVersion: String, calibration: LensCalibration?, whiteBalance: WhiteBalance,
                exposures: [ExposureEntry] = []) {
        self.plan = plan
        self.startedAt = startedAt
        self.result = result
        self.appBuild = appBuild
        self.phoneModel = phoneModel
        self.iosVersion = iosVersion
        self.calibration = calibration
        self.whiteBalance = whiteBalance
        self.exposures = exposures
    }

    public var isFinished: Bool { result != nil }

    /// Dates are kept to the second.
    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        // One odd reading from the camera must not cost the whole record.
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return try encoder.encode(self)
    }

    public init(jsonData: Data) throws {
        struct Version: Decodable { var version: Int }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        let version = try decoder.decode(Version.self, from: jsonData).version
        guard version <= Self.currentVersion else { throw SidecarError.newerVersion(version) }
        self = try decoder.decode(TakeSidecar.self, from: jsonData)
    }
}

public enum SidecarError: LocalizedError, Hashable, Sendable {
    case newerVersion(Int)
    public var errorDescription: String? {
        switch self {
        case .newerVersion(let version):
            "This take's details were written by a newer version of the app (format \(version))."
        }
    }
}
