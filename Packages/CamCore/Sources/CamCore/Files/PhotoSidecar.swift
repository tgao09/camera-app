import Foundation

/// The JSON file beside each photo, `P0001_1530_24mm.json`. It is written right after the photo itself, and again when
/// a finished picture is made. The photo file is never touched again.
public struct PhotoSidecar: Codable, Hashable, Sendable {
    /// The picture made from the photo, with its look.
    public struct Finished: Codable, Hashable, Sendable {
        public var fileName: String
        public var look: Look?
        public var madeAt: Date
        public var seconds: Double          // how long it took
        public var isHalfSize: Bool         // memory was short, so a full-size pass is still to come
        public var framing: FramingGuide?   // what it is cropped to, nil = the full picture
        public init(fileName: String, look: Look?, madeAt: Date, seconds: Double, isHalfSize: Bool = false,
                    framing: FramingGuide? = nil) {
            self.fileName = fileName
            self.look = look
            self.madeAt = madeAt
            self.seconds = seconds
            self.isHalfSize = isHalfSize
            self.framing = framing
        }
    }

    public static let currentVersion = 1

    public var version = PhotoSidecar.currentVersion
    public var fileName: String             // "P0001_1530_24mm.dng"
    public var mode: PhotoMode
    public var stop: FocalStop
    public var takenAt: Date
    public var width: Int                   // as the camera announced it, before any turning
    public var height: Int
    public var requested: ExposureRequest
    public var frame: FrameInfo             // what the photo was really taken with
    public var wasExposureChanged: Bool
    public var whiteBalance: TakeSidecar.WhiteBalance
    /// The look to finish it with. nil = the normal view.
    public var look: Look?
    /// What the finished picture is cropped to. The RAW file always keeps everything. nil = the full picture.
    public var framing: FramingGuide?
    /// How the screen showed the picture. nil in older files.
    public var turn: ScreenTurn?
    /// The same seed gives the same grain again.
    public var seed: UInt32
    /// False for "RAW only" and for Apple's own HEIF: nothing is waiting to be made.
    public var wantsFinished: Bool
    public var finished: Finished?
    public var appBuild: String
    public var phoneModel: String           // "iPhone19,2"
    public var iosVersion: String

    public init(fileName: String, mode: PhotoMode, stop: FocalStop, takenAt: Date, width: Int, height: Int,
                requested: ExposureRequest, frame: FrameInfo, wasExposureChanged: Bool,
                whiteBalance: TakeSidecar.WhiteBalance, look: Look?, framing: FramingGuide? = nil, turn: ScreenTurn? = nil,
                seed: UInt32 = .random(in: 0 ... .max),
                wantsFinished: Bool, finished: Finished? = nil, appBuild: String, phoneModel: String, iosVersion: String) {
        self.fileName = fileName
        self.mode = mode
        self.stop = stop
        self.takenAt = takenAt
        self.width = width
        self.height = height
        self.requested = requested
        self.frame = frame
        self.wasExposureChanged = wasExposureChanged
        self.whiteBalance = whiteBalance
        self.look = look
        self.framing = framing == FramingGuide.none ? nil : framing
        self.turn = turn
        self.seed = seed
        self.wantsFinished = wantsFinished
        self.finished = finished
        self.appBuild = appBuild
        self.phoneModel = phoneModel
        self.iosVersion = iosVersion
    }

    /// True while a finished picture, or its full-size version, is still to be made. Also after another look was picked:
    /// `finished.look` is the look that was asked for, even if a simpler one had to stand in for it.
    public var needsFinishing: Bool {
        guard wantsFinished else { return false }
        guard let finished else { return true }
        return finished.isHalfSize || finished.look != look || finished.framing != framing
    }

    /// Dates are kept to the second.
    public func jsonData() throws -> Data { try SidecarJSON.encode(self) }

    public init(jsonData: Data) throws {
        self = try SidecarJSON.decode(PhotoSidecar.self, from: jsonData, newest: Self.currentVersion)
    }
}
