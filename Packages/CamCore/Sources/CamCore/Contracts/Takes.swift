import Foundation

public struct FrameInfo: Codable, Hashable, Sendable {
    public var ptsSeconds: Double
    public var lens: Lens
    public var iso: Double
    public var shutterSeconds: Double
    public var aperture: Double
    public var infoIsFromFrame: Bool   // false = copied from the device, may lag a frame or two
    public init(ptsSeconds: Double, lens: Lens, iso: Double, shutterSeconds: Double,
                aperture: Double, infoIsFromFrame: Bool) {
        self.ptsSeconds = ptsSeconds
        self.lens = lens
        self.iso = iso
        self.shutterSeconds = shutterSeconds
        self.aperture = aperture
        self.infoIsFromFrame = infoIsFromFrame
    }
}

public struct ProStorageState: Codable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable { case unsupported, notConfigured, error, busy, ready }
    public var status: Status
    public var initialBytes: Int64
    public var remainingBytes: Int64
    public init(status: Status, initialBytes: Int64, remainingBytes: Int64) {
        self.status = status
        self.initialBytes = initialBytes
        self.remainingBytes = remainingBytes
    }
}

public enum FramingGuide: String, Codable, CaseIterable, Sendable {
    case none, r16x9, r9x16, r239, r4x5, r1x1, r4x3
}

public struct TakePlan: Codable, Hashable, Sendable {
    public var id: UUID
    public var mode: VideoMode
    public var stop: FocalStop
    public var fileName: String        // "A003_1530_24mm_LOG2.mov"
    public var usesProStorage: Bool
    public var recordsAudio: Bool
    public var look: Look?             // shown in the preview, and kept so a finished copy can repeat it
    public var bakesLook: Bool         // v5: the look goes into the file and there is no clean take
    public var framing: FramingGuide
    public var steadiness: Steadiness? // nil = iOS left the picture as it was
    public var turn: ScreenTurn?       // how the screen showed the picture. nil in older files and in the phone test
    public init(id: UUID = UUID(), mode: VideoMode, stop: FocalStop, fileName: String,
                usesProStorage: Bool, recordsAudio: Bool, look: Look? = nil,
                bakesLook: Bool = false, framing: FramingGuide = .none,
                steadiness: Steadiness? = nil, turn: ScreenTurn? = nil) {
        self.id = id
        self.mode = mode
        self.stop = stop
        self.fileName = fileName
        self.usesProStorage = usesProStorage
        self.recordsAudio = recordsAudio
        self.look = look
        self.bakesLook = bakesLook
        self.framing = framing
        self.steadiness = steadiness
        self.turn = turn
    }
}

public struct TakeResult: Codable, Hashable, Sendable {
    public var plan: TakePlan
    public var startedAt: Date
    public var durationSeconds: Double
    public var videoFrames: Int
    public var droppedFrames: Int
    public var failedAppends: Int
    public var bytes: Int64
    public var firstFrame: FrameInfo?
    public var endReason: String       // "user", "storageLow", "thermal", "interrupted", "error: ..."
    public init(plan: TakePlan, startedAt: Date, durationSeconds: Double, videoFrames: Int,
                droppedFrames: Int, failedAppends: Int, bytes: Int64, firstFrame: FrameInfo?,
                endReason: String) {
        self.plan = plan
        self.startedAt = startedAt
        self.durationSeconds = durationSeconds
        self.videoFrames = videoFrames
        self.droppedFrames = droppedFrames
        self.failedAppends = failedAppends
        self.bytes = bytes
        self.firstFrame = firstFrame
        self.endReason = endReason
    }
}

public enum CubeInput: String, Codable, Sendable { case appleLog2, appleLog, rec709 }

/// How a look of the app bends its film. It has no sliders, and a saved look keeps it.
public struct FilmTone: Codable, Hashable, Sendable {
    public var saturation: Double      // 0...1, of the light before it reaches the film. 1 = as it is
    public var shadows: Double         // 0...1, extra light in the shadows, up to 3 stops far below middle grey
    public var softness: Double        // 0...4 times the blur of the print. 1 = as the engine has it
    public var grainColour: Double     // 0...1, 0 = grey grain, 1 = as the film has it
    public init(saturation: Double, shadows: Double, softness: Double, grainColour: Double) {
        self.saturation = saturation
        self.shadows = shadows
        self.softness = softness
        self.grainColour = grainColour
    }

    /// Takes color out of linear Rec.2020, exactly as the engine does it.
    public var lessColour: Matrix3 {
        let weights = [0.2627002120, 0.6779980715, 0.0593017165]
        return Matrix3((0..<9).map { (1 - saturation) * weights[$0 % 3] + ($0 % 4 == 0 ? saturation : 0) })
    }
}

public struct FilmSettings: Codable, Hashable, Sendable {
    public var stockID: String
    public var printID: String?        // nil = slide film viewed directly
    public var exposureEV: Double = 0
    public var printEV: Double = 0
    public var pushPullStops: Double = 0
    public var grain: Double = 1       // 0...2
    public var halation: Double = 1    // 0...2
    public var mist: Double = 0        // 0...1
    public var vignette: Double = 0    // 0...1
    public var gateWeave: Double = 0   // 0...1, v5
    public var gateWidthMM: Double = 24.9
    public var tone: FilmTone?         // nil = the film as it is, and in files from before
    var anamorphicShare: Double?        // nil in files from before, and at 0
    /// 0...1: light streaks and the bent picture of an anamorphic lens, made by the app.
    public var anamorphic: Double {
        get { anamorphicShare ?? 0 }
        set { anamorphicShare = newValue == 0 ? nil : newValue }
    }
    var flareTintShare: Double?         // nil in files from before, and at 0
    /// 0 = flares have the color of their lamp, 1 = that of the lens's coating.
    public var flareTint: Double {
        get { flareTintShare ?? 0 }
        set { flareTintShare = newValue == 0 ? nil : newValue }
    }
    var flareHuePlace: Double?          // nil in files from before, and at the usual blue
    /// The color of the coating, 0...1 around the color wheel.
    public var flareHue: Double {
        get { flareHuePlace ?? LookSlider.usualFlareHue }
        set { flareHuePlace = newValue == LookSlider.usualFlareHue ? nil : newValue }
    }
    public init(stockID: String, printID: String?) {
        self.stockID = stockID
        self.printID = printID
    }
}

/// What the app itself adds around a look. Film looks have their own sliders in `FilmSettings`.
public struct LookEffects: Codable, Hashable, Sendable {
    public var exposureEV: Double      // -2...2, light before the LUT
    public var grain: Double           // 0...2
    public var halation: Double        // 0...2
    public var mist: Double            // 0...1
    public var vignette: Double        // 0...1
    var anamorphicShare: Double?       // nil in files from before, and at 0
    /// 0...1: light streaks and the bent picture of an anamorphic lens.
    public var anamorphic: Double {
        get { anamorphicShare ?? 0 }
        set { anamorphicShare = newValue == 0 ? nil : newValue }
    }
    var flareTintShare: Double?         // nil in files from before, and at 0
    /// 0 = flares have the color of their lamp, 1 = that of the lens's coating.
    public var flareTint: Double {
        get { flareTintShare ?? 0 }
        set { flareTintShare = newValue == 0 ? nil : newValue }
    }
    var flareHuePlace: Double?          // nil in files from before, and at the usual blue
    /// The color of the coating, 0...1 around the color wheel.
    public var flareHue: Double {
        get { flareHuePlace ?? LookSlider.usualFlareHue }
        set { flareHuePlace = newValue == LookSlider.usualFlareHue ? nil : newValue }
    }
    public init(exposureEV: Double = 0, grain: Double = 0, halation: Double = 0, mist: Double = 0, vignette: Double = 0,
                anamorphic: Double = 0, flareTint: Double = 0, flareHue: Double = LookSlider.usualFlareHue) {
        self.exposureEV = exposureEV
        self.grain = grain
        self.halation = halation
        self.mist = mist
        self.vignette = vignette
        anamorphicShare = anamorphic == 0 ? nil : anamorphic
        flareTintShare = flareTint == 0 ? nil : flareTint
        flareHuePlace = flareHue == LookSlider.usualFlareHue ? nil : flareHue
    }
}

public struct Look: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: Codable, Hashable, Sendable {
        case film(FilmSettings)
        /// `file` is relative to Application Support/LUTs. "bundle:day250.cube" is one that ships with the app.
        case cube(file: String, input: CubeInput)
    }
    public var id: String              // "film.day250.print83", "cube.<first 12 of sha256>"
    public var name: String            // what the button shows
    public var kind: Kind
    public var strength: Double        // 0...1, cube looks only
    public var effects: LookEffects?   // cube looks only, nil = the plain LUT
    public init(id: String, name: String, kind: Kind, strength: Double = 1, effects: LookEffects? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.strength = strength
        self.effects = effects
    }
}
