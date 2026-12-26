import Foundation

/// Where a take is written.
public enum RecordPlace: String, Codable, CaseIterable, Sendable {
    case fast       // Pro Video Storage, ProRes only
    case phone      // the app's own folder, HEVC only
    case drive

    public var title: String {
        switch self {
        case .fast: "Phone, fast space"
        case .phone: "Phone"
        case .drive: "SSD"
        }
    }

    /// `wanted` is the person's choice. Inside the phone the codec decides, because iOS takes nothing but ProRes
    /// into the reserved space, and ProRes nowhere else.
    public static func place(for codec: VideoCodec, wanted: RecordPlace, hasDrive: Bool) -> RecordPlace {
        if wanted == .drive, hasDrive { return .drive }
        return codec.usesProStorage ? .fast : .phone
    }
}

/// Why iOS advises against a drive.
public enum DriveWarning: String, Codable, CaseIterable, Sendable {
    case encrypted, fileSystem, slow, unknownSpeed, other

    public var text: String {
        switch self {
        case .encrypted: "The drive is encrypted, which can slow it down."
        case .fileSystem: "The drive's format isn't supported. Use exFAT or APFS."
        case .slow: "The drive is too slow for ProRes."
        case .unknownSpeed: "The drive's speed is unknown."
        case .other: "iOS doesn't recommend this drive for video."
        }
    }
}

/// Where the movie of a take is on a drive. iOS picks the file's name, so the take's details hold both names.
public struct DriveFile: Codable, Hashable, Sendable {
    public var driveID: String
    public var driveName: String
    public var url: URL
    /// Finds the file again after the drive was away. nil until the file exists.
    public var bookmark: Data?

    public init(driveID: String, driveName: String, url: URL, bookmark: Data? = nil) {
        self.driveID = driveID
        self.driveName = driveName
        self.url = url
        self.bookmark = bookmark
    }

    /// "DCIM/100APPLE/IMG_0001.MOV", as a computer shows it.
    public var path: String {
        let parts = url.pathComponents
        return (parts.lastIndex(of: "DCIM").map { parts[$0...] } ?? parts.suffix(1)).joined(separator: "/")
    }
}

extension VideoMode {
    /// Too much data for the phone, so it is offered only while takes go to a drive.
    public var needsDrive: Bool { codec.usesProStorage && rate.value > 30.5 }
}

extension FormatChoice {
    public static let driveRates = [FrameRate(frames: 60), FrameRate(frames: 100), FrameRate(frames: 120)]

    /// The ProRes modes above 30 frames a second that the camera has a format for.
    public static func driveModes(in formats: [FormatRecord]) -> [VideoMode] {
        [VideoMode.Source.log2, .log2OpenGate, .rawOpenGate].flatMap { source in
            driveRates.map { standardMode(source, rate: $0) }
        }.filter { index(for: .video($0), in: formats) != nil }
    }
}

extension LensCapabilities {
    /// What can be chosen right now.
    public func videoModes(onDrive: Bool) -> [VideoMode] { onDrive ? videoModes + driveModes : videoModes }
}
