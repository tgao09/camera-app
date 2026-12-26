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
    public var drive: DriveFile?        // nil = the movie is on the phone

    public init(plan: TakePlan, startedAt: Date, result: TakeResult? = nil, appBuild: String, phoneModel: String,
                iosVersion: String, calibration: LensCalibration?, whiteBalance: WhiteBalance,
                exposures: [ExposureEntry] = [], drive: DriveFile? = nil) {
        self.plan = plan
        self.startedAt = startedAt
        self.result = result
        self.appBuild = appBuild
        self.phoneModel = phoneModel
        self.iosVersion = iosVersion
        self.calibration = calibration
        self.whiteBalance = whiteBalance
        self.exposures = exposures
        self.drive = drive
    }

    public var isFinished: Bool { result != nil }

    /// Dates are kept to the second.
    public func jsonData() throws -> Data { try SidecarJSON.encode(self) }

    public init(jsonData: Data) throws {
        self = try SidecarJSON.decode(TakeSidecar.self, from: jsonData, newest: Self.currentVersion)
    }
}

public enum SidecarError: LocalizedError, Hashable, Sendable {
    case newerVersion(Int)
    public var errorDescription: String? {
        switch self {
        case .newerVersion(let version):
            "These details were written by a newer version of the app (format \(version))."
        }
    }
}
