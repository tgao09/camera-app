# Shared contracts

Every package codes against these types, so packages can be built in parallel. The `CamCore` types were compiled and tested with Swift 6.4.4, and the app-layer protocols type-check against stand-ins for Apple’s frameworks. The complete files, with the public initialisers left out below, are in the project’s Library under `spec/reference/`. WP-01 copies them in unchanged.

A later package that must change a shared type edits this tab’s copy in `docs/spec/` in the same commit, and says so in its summary.

## Rules for all shared types

- `CamCore` is a pure Swift package. It imports Foundation only, builds on Linux, and holds no Apple camera types.
- Everything crossing a queue is `Sendable`. Types that wrap Apple buffers are `@unchecked Sendable` and immutable after creation.
- Units are in the name or fixed here: seconds, stops (EV), Kelvin, bytes, pixels. Log code values are 0 to 1, where 0 is 10-bit code 64 and 1 is code 940.
- Linear light uses 1.0 = 100% reflectance, so 18% grey is 0.18 and Apple Log tops out at 12.0.

## CamCore: lenses and modes

File: `Packages/CamCore/Sources/CamCore/Contracts/Modes.swift`

```swift
import Foundation

public enum Lens: String, Codable, CaseIterable, Sendable {
    case ultraWide13, wide24, tele100
}

/// The five buttons on the lens rail. 48 and 200 are 2x crops of 24 and 100.
public enum FocalStop: Int, Codable, CaseIterable, Sendable {
    case mm13 = 13, mm24 = 24, mm48 = 48, mm100 = 100, mm200 = 200
    public var lens: Lens {
        switch self {
        case .mm13: .ultraWide13
        case .mm24, .mm48: .wide24
        case .mm100, .mm200: .tele100
        }
    }
    public var zoomFactor: Double { self == .mm48 || self == .mm200 ? 2 : 1 }
}

/// frames per `seconds`: 24/1, 24000/1001, 25/1, 30000/1001 ...
public struct FrameRate: Codable, Hashable, Sendable {
    public var frames: Int32
    public var seconds: Int32
    public var value: Double { Double(frames) / Double(seconds) }
    /// Whole frames per timecode second: 24 for both 24 and 23.976.
    public var timecodeBase: Int { Int(value.rounded()) }
    public static let fps24 = FrameRate(frames: 24)
}

public enum VideoCodec: String, Codable, Sendable {
    case proRes422HQ, proRes422, proRes422LT, proResRAW, hevc10
}

public struct VideoMode: Codable, Hashable, Sendable {
    public enum Source: String, Codable, Sendable {
        case log2            // Apple's processed picture, Apple Log 2, 16:9
        case log2OpenGate    // same, 4:3, 1920x1440
        case rawOpenGate     // ProRes RAW, 4224x3024
        case ownLogOpenGate  // our own develop of the Bayer frame, 4224x3024 (v5)
    }
    public var source: Source
    public var width: Int
    public var height: Int
    public var rate: FrameRate
    public var codec: VideoCodec
    public var isRAW: Bool { source == .rawOpenGate }
    public var isOpenGate: Bool { source != .log2 }
    /// Open gate frames stay at zoom 1.0, so 48 and 200 mm are disabled.
    public var allowsCropStops: Bool { source == .log2 }
}

public enum PhotoMode: String, Codable, CaseIterable, Sendable {
    case proRAW48   // 8064x6048 Apple ProRAW DNG
    case heif48     // 8064x6048 processed HEIF
    case bayer12    // 4032x3024 plain Bayer RAW DNG
}

public enum CaptureMode: Codable, Hashable, Sendable {
    case video(VideoMode)
    case photo(PhotoMode)
}
```

## CamCore: controls and readouts

File: `Contracts/Controls.swift`

```swift
public enum Setting<Value: Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
    case auto
    case manual(Value)
    public var manualValue: Value? { if case .manual(let v) = self { v } else { nil } }
}

public struct ExposureRequest: Codable, Hashable, Sendable {
    public var aperture: Setting<Double> = .auto        // f-number
    public var shutterSeconds: Setting<Double> = .auto
    public var iso: Setting<Double> = .auto
    public var biasEV: Double = 0                       // ignored when nothing is auto
    public var isFullyManual: Bool {
        aperture.manualValue != nil && shutterSeconds.manualValue != nil && iso.manualValue != nil
    }
}

public struct UnitPoint2: Codable, Hashable, Sendable { public var x: Double; public var y: Double }

public enum FocusRequest: Codable, Hashable, Sendable {
    case continuous
    case point(UnitPoint2)      // 0...1 in sensor space, (0,0) top left in landscape right
    case manual(Double)         // lens position, 0 near ... 1 far
}

public enum WhiteBalanceRequest: Codable, Hashable, Sendable {
    case auto
    case lockCurrent
    case manual(kelvin: Double, tint: Double)
}

public struct CameraReadout: Codable, Hashable, Sendable {
    public var aperture: Double
    public var shutterSeconds: Double
    public var iso: Double
    public var lensPosition: Double
    public var kelvin: Double
    public var tint: Double
    public var meterOffsetEV: Double
    public var isFocusing: Bool
}

public struct LensCapabilities: Codable, Hashable, Sendable {
    public var lens: Lens
    public var apertureStops: [Double]           // one item = fixed iris
    public var apertureRange: ClosedRange<Double>
    public var isoRange: ClosedRange<Double>
    public var shutterRange: ClosedRange<Double> // seconds
    public var maxZoomBeforeUpscale: Double
    public var supportsManualFocus: Bool
    public var videoModes: [VideoMode]
    public var photoModes: [PhotoMode]
}

public enum ThermalLevel: String, Codable, Sendable { case nominal, fair, serious, critical, shutdown }
```

File: `Controls/ExposureResolution.swift`, finished and tested. It decides what to do when the camera refuses a mix of auto and manual.

```swift
public enum ExposureControl: String, Codable, CaseIterable, Sendable { case iris, shutter, iso }

public struct ExposureResolution: Codable, Hashable, Sendable {
    public var request: ExposureRequest
    public var madeManual: [ExposureControl]
    public var madeAuto: [ExposureControl]
    public var wasRefused: Bool        // nothing was accepted, `request` is the last one that worked
}

/// Tries the wanted mix, then makes ISO, shutter and iris manual one after the other at their current values,
/// and as the last step gives the iris back to the camera. Asks `supports` at most 5 times.
public func resolveExposure(_ wanted: ExposureRequest, readout: CameraReadout, lastAccepted: ExposureRequest,
                            supports: (ExposureRequest) -> Bool) -> ExposureResolution
```

## CamCore: frames, takes, storage, looks

File: `Contracts/Takes.swift`

```swift
public struct FrameInfo: Codable, Hashable, Sendable {
    public var ptsSeconds: Double
    public var lens: Lens
    public var iso: Double
    public var shutterSeconds: Double
    public var aperture: Double
    public var infoIsFromFrame: Bool   // false = copied from the device, may lag a frame or two
}

public struct ProStorageState: Codable, Hashable, Sendable {
    public enum Status: String, Codable, Sendable { case unsupported, notConfigured, error, busy, ready }
    public var status: Status
    public var initialBytes: Int64
    public var remainingBytes: Int64
}

public enum FramingGuide: String, Codable, CaseIterable, Sendable {
    case none, r16x9, r9x16, r239, r4x5, r1x1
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
    public var squeeze: Double?        // of an anamorphic lens, such as 1.33. nil = an ordinary one. Read `desqueeze`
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
}

public enum CubeInput: String, Codable, Sendable { case appleLog2, appleLog, rec709 }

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
}

/// What the app itself adds around a look. Film looks have their own sliders in `FilmSettings`.
public struct LookEffects: Codable, Hashable, Sendable {
    public var exposureEV: Double      // -2...2, light before the LUT
    public var grain: Double           // 0...2
    public var halation: Double        // 0...2
    public var mist: Double            // 0...1
    public var vignette: Double        // 0...1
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
}
```

File: `Contracts/FrameColour.swift`, with the tested decode in `Colour/FrameDecode.swift`. Log frames use `.appleLog2`. Photo and RAW preview frames say here how to read them.

```swift
public struct FrameColour: Codable, Hashable, Sendable {
    public enum Transfer: String, Codable, Sendable { case appleLog, rec709, sRGB, hlg }
    public enum Primaries: String, Codable, Sendable { case appleWideGamut, rec2020, displayP3, rec709 }
    public enum Matrix: String, Codable, Sendable { case bt2020, bt709, bt601 }
    public var transfer: Transfer
    public var primaries: Primaries
    public var matrix: Matrix
    public var isFullRange: Bool
    public var bitDepth: Int            // 8 or 10
    public static let appleLog2: FrameColour
    public static let untagged: FrameColour   // sRGB curve, P3, BT.601, 8-bit full range
    /// The reference for every shader that reads camera frames.
    public func linearRec2020(y: Double, cb: Double, cr: Double) -> (Double, Double, Double)
}
```

File: `Contracts/Diagnostics.swift`. `CameraDiagnostics` holds the layout, `hardwareCost`, codec and pixel format lists, dropped frames, whether frames carry Exif, and one `FormatRecord` per camera format, with the fields of `formats` in the report file.

## CamCore: clip calibration

File: `Colour/Calibration.swift`. `ClipCurve`, `ClipModel` and `ZebraThresholds` are described in **Colour and clipping**.

```swift
/// The measured clip point of one lens, saved in calibration.json.
public struct LensCalibration: Codable, Hashable, Sendable {
    public var lens: Lens
    public var red: ClipCurve
    public var green: ClipCurve
    public var blue: ClipCurve
    public var kelvin: Double          // white balance during the measurement
    public var measuredAt: Date?       // nil = the built-in default, not a measurement
    public var notes: [String]
    public static func builtIn(_ lens: Lens) -> LensCalibration
    public func thresholds(iso: Double) -> (red: ZebraThresholds, green: ZebraThresholds, blue: ZebraThresholds)
}
```

## App layer: protocols between modules

File: `App/Support/Protocols.swift`. These may import Apple frameworks.

```swift
import AVFoundation
import CamCore
import CoreVideo
import Foundation
import Metal

enum FrameKind: Sendable { case log2YCbCr, bayer12, rawPreviewYCbCr, photoPreview }

struct CameraFrame: @unchecked Sendable {
    let sampleBuffer: CMSampleBuffer
    let pixelBuffer: CVPixelBuffer
    let kind: FrameKind
    let colour: FrameColour          // from the frame's own tags
    let info: FrameInfo
}

/// Which outputs the session carries. See the Architecture section of the spec.
enum CaptureLayout: String, Codable, CaseIterable, Sendable { case singleStream, rawDual, movieFile, photo }

/// Called on the media queue. Return within 2 ms; hand slow work to your own queue.
protocol FrameConsumer: AnyObject, Sendable {
    func consume(_ frame: CameraFrame)
}

struct CameraSnapshot: Sendable, Equatable {
    enum Phase: Sendable, Equatable {
        case idle, needsPermission, starting, running, interrupted(String), failed(String)
    }
    var phase: Phase = .idle
    var mode: CaptureMode?
    var layout: CaptureLayout?            // movieFile: no frames arrive, the screen shows the preview layer
    var stop: FocalStop = .mm24
    var capabilities: LensCapabilities?
    var exposure = ExposureRequest()      // what the camera accepted
    var exposureChange: ExposureResolution? // set when the last request had to be changed or was refused
    var requestedExposure = ExposureRequest() // the request that the two above answer
    var focus: FocusRequest = .continuous
    var whiteBalance: WhiteBalanceRequest = .auto
    var readout: CameraReadout?
    var thermal: ThermalLevel = .nominal
    /// When the newest exposure request reached the frames, on their own clock (`FrameInfo.ptsSeconds`).
    /// nil while a request is on its way, and when iOS never said.
    var exposureSettledPTS: Double?
    var photoReadiness: PhotoReadiness = .off
    var recording: RecorderStatus = .idle
    /// A take the camera ended by itself, because of heat, a call or an error. `stopRecording` returns it once more.
    /// Gone when the next take starts.
    var endedTake: TakeResult?
    var message: CameraMessage?           // the last thing the camera had to say without being asked
}

/// Whether the camera takes the next photo at once.
enum PhotoReadiness: Sendable, Equatable {
    case off            // not in photo mode, or not running
    case ready
    case pausing        // for a moment between two shots, too short to show
    case busy           // still exposing or processing
}

/// The `id` tells two equal texts apart, so each is shown once.
struct CameraMessage: Sendable, Equatable, Identifiable {
    let id: UUID
    let text: String
    init(_ text: String) {
        id = UUID()
        self.text = text
    }
}

/// Connects a preview layer to the session without handing the session out. Only the movieFile layout needs it.
protocol CameraPreviewSource: Sendable {
    @MainActor func attach(to layer: AVCaptureVideoPreviewLayer)
    @MainActor func detach(from layer: AVCaptureVideoPreviewLayer)
}

protocol CameraControlling: Actor {
    nonisolated var previewSource: any CameraPreviewSource { get }
    /// The latest snapshot at once, then every change. Buffering policy: newest 1.
    func snapshots() -> AsyncStream<CameraSnapshot>
    func start() async
    func stop() async
    /// `layout` nil = the best layout known to work on this phone.
    func apply(_ mode: CaptureMode, layout: CaptureLayout?) async throws
    func select(_ stop: FocalStop) async throws
    func set(exposure: ExposureRequest)
    func set(focus: FocusRequest)
    func set(whiteBalance: WhiteBalanceRequest)
    func setConsumers(_ consumers: [any FrameConsumer])
    /// `url` is the final place of the file. WP-25 picks it, or iOS does on an external drive (WP-52).
    func startRecording(_ plan: TakePlan, to url: URL) async throws
    func stopRecording(reason: String) async throws -> TakeResult
    func capturePhoto(_ mode: PhotoMode) async throws -> CapturedPhoto
    /// For the test bench and the report.
    func diagnostics() async -> CameraDiagnostics
}

struct CapturedPhoto: Sendable {
    let fileData: Data           // DNG or HEIF exactly as the system wrote it
    let mode: PhotoMode
    let info: FrameInfo
    let requested: ExposureRequest
    let wasExposureChanged: Bool // the system used other values than requested
    let takenAt: Date
    let stop: FocalStop
    let whiteBalance: TakeSidecar.WhiteBalance
    let width: Int               // as the camera announced it, before any turning
    let height: Int
}

enum RecorderStatus: Sendable, Equatable {
    case idle, arming, recording(seconds: Double, dropped: Int), finishing, failed(String)
}

/// Values only the camera actor can read, collected right before a take starts.
struct RecorderSetup: @unchecked Sendable {
    var videoSettings: [String: Any]
    var metadata: [AVMetadataItem]            // required for ProRes RAW
    var timeScale: CMTimeScale
    var rotationDegrees: Double               // written as the track transform, pixels never rotate
    var movieOutput: AVCaptureMovieFileOutput? // movieFile layout only
}

/// Implemented by SampleRecorder (AVAssetWriter) and MovieFileRecorder (AVCaptureMovieFileOutput),
/// and OwnLogRecorder, for our own Log and for baked looks. RecorderFactory picks one for each take.
/// The camera actor calls it, because the outputs belong to the session.
protocol TakeRecording: FrameConsumer {
    func statuses() -> AsyncStream<RecorderStatus>
    /// Called on the media queue, like `consume`.
    func consumeAudio(_ sampleBuffer: CMSampleBuffer)
    func start(_ plan: TakePlan, to url: URL, setup: RecorderSetup) async throws
    func stop(reason: String) async throws -> TakeResult
}

/// The camera actor calls this once per take.
typealias RecorderFactory = @Sendable (TakePlan, CaptureLayout) throws -> any TakeRecording

protocol ProStorageProviding: AnyObject, Sendable {
    var state: ProStorageState { get }
    func states() -> AsyncStream<ProStorageState>
    func replenish() async
    @MainActor func openSettings()
}

/// Everything the preview needs to draw. AppModel builds it, PreviewRenderer applies it to the next frame.
struct PreviewSettings: Sendable, Equatable {
    var look: Look?                       // nil = normal view
    var calibration: LensCalibration?     // nil hides the zebras
    var showsZebras = true
    var showsFalseColour = false
    var desqueeze: Double = 1             // anamorphic, 1 = off
}

struct PreviewStats: Sendable, Equatable {
    var drawn = 0
    var skipped = 0
    var gpuMilliseconds: Double = 0       // rolling average of 60 frames
}

protocol PreviewRendering: FrameConsumer {
    func update(_ settings: PreviewSettings)
    func stats() -> PreviewStats
    /// Used from the next frame on. nil = the normal view for looks of that kind.
    func setLookRenderers(cube: (any LookRendering)?, film: (any LookRendering)?)
}

/// One device for the whole app, and two queues so that finishing never waits in the preview's line.
enum GPU {
    static let device = MTLCreateSystemDefaultDevice()!     // every supported iPhone and the Simulator have one
    static let previewQueue = device.makeCommandQueue()!
    static let workQueue = device.makeCommandQueue()!       // finished copies, photos, benchmarks
}

struct LookBusy: Error {}

/// Implemented by CubeRenderer (v2) and FilmEngineRenderer (v3).
protocol LookRendering: AnyObject, Sendable {
    /// Call it again when the size, the look or the frames' color tags change. May take a while: never on the main thread.
    func prepareLive(width: Int, height: Int, look: Look, colour: FrameColour) throws
    /// Encodes one frame into `commandBuffer`. `output` is .rgba16Float, linear Display P3, with the usage `.renderTarget`:
    /// the film engine draws into it.
    /// Throws `LookBusy` while a prepare is running, and the caller then keeps the last picture.
    func encodeLive(_ commandBuffer: any MTLCommandBuffer, luma: any MTLTexture, chroma: any MTLTexture,
                    output: any MTLTexture, frameIndex: Int) throws
    /// Renders the rows `rows` of the whole photo `input` (.rgba16Float, linear Rec.2020). `output` is .rgba16Float,
    /// linear Display P3, as wide as the photo and exactly `rows.count` high, and with the usage `.renderTarget`. Returns when the GPU is done.
    func renderStill(input: any MTLTexture, look: Look, rows: Range<Int>, output: any MTLTexture, seed: UInt32) throws
}
```

## App state

`AppModel` is the only object SwiftUI views read. It is `@MainActor @Observable final class`, owns the camera, recorder, storage and stores as protocol types, and copies their streams into plain properties. Views never touch AVFoundation. `AppModel.init(environment:)` takes a struct of protocol values, so tests and the Simulator pass fakes.

To keep packages apart, `AppModel` holds one small `@MainActor @Observable` model per feature. WP-01 creates each one as an empty class in its owner’s folder, and the owner fills it.

| Property | Class and file | Filled by | Holds |
| --- | --- | --- | --- |
| `camera` | `Capture/CameraModel.swift` | WP-10 | The latest `CameraSnapshot`, and one method per control request |
| `dial` | `UI/Dial/DialModel.swift` | WP-20 | Which value has the dial, and its position |
| `drive` | `Store/ExternalDriveModel.swift` | WP-52 | The connected drive, and where takes go |
| `takes` | `Store/TakesModel.swift` | WP-25 | Record state, seconds left, the take list |
| `looks` | `Store/LooksModel.swift` | WP-22, then WP-42 | All looks, the active one for video and for photo |
| `baked` | `Record/BakedLookModel.swift` | WP-51 | The switch *Record the look into the file*, one for each kind of video, in memory only |
| `calibration` | `Diagnostics/CalibrationModel.swift` | WP-23 | One `LensCalibration` per lens, progress of a run |
| `photo` | `Photo/PhotoModel.swift` | WP-31 | Photo mode, pending develops, last picture |
| `scopes` | `Render/ScopesModel.swift` | WP-43 | Histogram bins, which overlays are on |
| `finish` | `Finish/FinishModel.swift` | WP-41 | The queue of finished copies and its progress |
| `screen` | `UI/Main/MainScreenModel.swift` | WP-21 | What is open, the record button, the focus box |
| `settings` | `Store/SettingsModel.swift` | WP-03 | Everything that survives a relaunch |
| `report` | `Diagnostics/ReportModel.swift` | WP-03 | The offer after a crash, and the report file |
| `bench` | `Diagnostics/BenchRunner.swift` | WP-13 | The guided phone test: its screen, the running check, the results |

WP-01 gave some of these models their first members, because `AppModel` or a package in an earlier wave needs the names. The owner may add to them and change how they work, but keeps the names:

- `CameraModel` already passes every control on to the camera: `setIris`, `setShutter(seconds:)`, `setShutterAngle`, `setISO`, `setBias`, `setExposure`, `setFocus`, `tapFocus`, `setWhiteBalance`, `select`, `apply`. Setters take a `Setting`, where `.auto` gives the value back to the camera.
- `TakesModel`: `status`, `secondsLeft`, `blockedReason`, `takes`, `toggleRecording()`. WP-25 added `library` (every `LibraryTake`, newest first), `fixes`, `refill()`, `recordHEVC()`, `reload()`, `rename`, `delete` and `onFinished`. It sets the first three itself, at least once a second.
- `LooksModel`: `looks`, `videoLook`, `photoLook`. Since WP-22 also `active` and `apply(_:)` for the current mode, `luts` for the imported ones and `isPickingFiles`, which opens the file picker. Every change of a look is saved. `CalibrationModel`: `measured`, `calibration(for:)`. WP-23 added `records` (with all measured points), `open(_:)` for its screen, `run(_:on:)`, which returns a `CalibrationRecord` that counts only after `use(_:)`, and `basis(for:)`, which is *default*, *measured* or *estimated*. While `isOpen`, its screen replaces the controls over the live picture.
- `PhotoModel`: `blockedReason`, `capture()`, which the shutter and the volume buttons call. WP-31 added `apply(_:)` to change the photo mode, `look` (nil in 48 HEIF), `photos` with the last 200, `finishing` and `problems`.
- `MainScreenModel`: `panel` (`.looks` or `.lookEditor`, shown in place of the dial), `sheet` (`.modes`, `.library`, `.photos`, `.settings`), `isDrawerOpen`, `pictureRect` (written by the picture view, in points of the whole screen), `isTakeRunning`, `pressRecord()`, `show(photo:)`, `focus`.
- `DialModel`: `owner`, `tap(_:)`, `toggleAuto(_:)`, `note`, and `isCoveredBySystem`, which WP-26 sets while the Camera Control overlay is on screen.
- `ScopesModel`: `showsZebras`, `showsFalseColour`, `desqueeze`, `consumer`. WP-43 added `showsHistogram`, `showsGrid`, `histogram` (the newest `HistogramReading`, about 12 a second while it is on) and `level`. Zebras, false color, histogram and grid are kept in `AppSettings`.

Rows in the drawer are `DrawerRow` (opens something, with `locksDuringTake` for modes) or `DrawerToggle` (with `usesLiveFrames` for zebras, false color and the histogram, which dims it in the basic preview, and `value` for a short word before the switch). Any other button that needs live frames gets `.needsLiveFrames(model)`.

`MainLayout` in `CamCore/Layout` holds the rectangle of every place on the main screen. Its Linux test proves that nothing overlaps, so change a place there and not in a view.

Three helpers are shared by everyone:

- `BannerModel` (`model.banner`): `show(_ text:)` or `show(_ error:)` puts a message in the one line at the top. `show(_:action:)` adds a button to it. Pass it to your model at `init`.
- `model.addFrameConsumer(_:)` and `removeFrameConsumer(_:)`: for something that wants frames for a while, such as a calibration run. Don't call `setConsumers` on the camera yourself.
- `Broadcaster<Value>` (`App/Support/Broadcaster.swift`): the latest value plus any number of `AsyncStream`s, callable from any queue. A listener that ends never takes the lock a sender holds, or both would wait for ever. Use it for `snapshots()`, `statuses()` and `states()`.

`AppInfo` holds the version, the build number and the commit of the build, for the report.

WP-03 added what every later package uses for failures, files and settings:

- `Log.info`, `.warning`, `.error(_ category:, _ message:, _ values:)`, from any queue: `Log.error(.camera, "format refused", ["cost": 1.2])`. `banner.show(error)` logs by itself.
- `try ObjC.catching("name of the call") { … }` returns what the call returns, or throws `ObjCError`. It logs by itself.
- `AppFolders`: one throwing function per folder and file, which creates the folder if needed. Use `environment.folders`, so tests get temporary ones. `AppFolders.day(_:)` makes the `2026-12-26` names.
- `SettingsStore` (`environment.settings`): `value`, `stream()` and `update { }` from any queue. `CaptureEngine` and the recorders get this one. Screens use `model.settings`, which has the same values by name. To add a setting, add a `var` with a default to `AppSettings`. Older files keep loading.
- `AppSettings.remember(_:for:iosBuild:works:)` and `layouts(for:iosBuild:thatWork:)` keep the result of each capture layout. `bytesPerSecond` is keyed by `VideoMode.settingsKey`.
- `model.report.store.set(.checks, results)` puts a part into the report. `SendReportButton(report: model.report)` makes the file and opens the share sheet.
- `DeviceInfo.iosBuild`, `.model` and `.freeBytes()`.

WP-11 added the real recorders. What their callers rely on:

- `Recorders.factory(settings:storage:)` in `App/Record/RecorderFactory.swift` is the real `RecorderFactory`. It returns a new recorder for every take.
- `start` returns when the recorder is armed. Frames and sound that arrive before that are ignored.
- When a take breaks, the status becomes `.failed(text)` and stays that way. The file is only closed by `stop(reason:)`, so call it then too. Its result has `endReason` `error: …`. Without an error, `endReason` is the reason that was passed in.
- Keep sending sound until `stop` has returned. The recorder takes it for up to 0.3 seconds, and no more frames.
- `SampleRecorder` writes `rotationDegrees` as the track transform. For `MovieFileRecorder` the engine sets the angle on the movie output’s video connection before `start`, except for RAW, which stays at 0.
- A take without a single frame returns 0 frames, `error: no frames`, and leaves no file.
- `droppedFrames` counts the holes between time stamps plus the frames the writer wasn’t ready for. `MovieFileRecorder` only knows it once the file is closed.
- `ProStorage.state` is `.busy` with 0 bytes until its first reading, a moment after launch. A new kind of recorder calls `takeStarted()` and `takeEnded()` on it, which turns the reading once a second on and off.
- ProRes without Pro Video Storage is refused inside the phone, and allowed on a drive (WP-52).
- A writer that takes no frame for a whole second ends the take with `error: writer too slow`.
- The recorder doesn’t refill Pro Video Storage. WP-25 calls `replenish()` after each take.

WP-15 added photo mode. What its callers rely on:

- `capturePhoto(mode)` needs the camera in `.photo(mode)` already, or throws `modeChanged`. It returns when the file is ready. The next call may start before that, as soon as `model.camera.isCaptureReady` is true. `snapshot.photoReadiness` tells a short pause from a busy camera, and the shutter button already follows both.
- It waits up to 2 seconds for the output, and briefly for an exposure change that is still on its way. Every call ends with a photo or an error, at the latest 30 seconds after the shutter fired.
- Changing the mode, the lens or leaving the app first waits up to 10 seconds for photos in progress. Between two photo modes on one lens nothing is set up again, so the picture doesn’t flash.
- A photo mode that the lens turns out not to offer throws `photoNotOffered` with the nearest one, and disappears from `capabilities.photoModes` until the next launch.
- `PhotoFiles` in `App/Capture/PhotoFiles.swift` names and writes photos. Use one instance for the whole app. Call `reserve(_:)` when the shutter is pressed and `save(_:at:look:wantsFinished:)` when the photo arrives, off the main thread. Hold a `BackgroundTime` from before `capturePhoto` until `save` has returned, or iOS may suspend the app in the middle of writing.
- `PhotoSidecar` in `CamCore/Files` is the JSON file beside each photo. It holds the requested and the real exposure, white balance, look, grain seed, and in `finished` the picture made from it. `needsFinishing` finds the photos still to be developed.
- RAW files carry a small preview picture, so `CGImageSource` can make a thumbnail without developing.

WP-31 added the photo screen, and the seam to WP-32:

- `PhotoFinishing` in `App/Photo/PhotoFinishing.swift` is what makes finished pictures. `AppModel` hands the `PhotoFinisher` from WP-32 to `PhotoModel` as `finisher`. It gets `start(report:)` once and `photoChanged(_:)` for each new photo or new look, and answers with `PhotoFinishEvent`s.
- A photo is named by the URL of its sidecar, and the sidecar on disk is the truth. Change it only through `model.photoFiles.change(_:)`, which throws when the photo was deleted. `model.photoFiles` is the one `PhotoFiles` of the app.
- `needsFinishing` is also true when `finished.look` isn't `look`, so a look picked in the viewer survives a restart. `finished.look` is therefore the look that was asked for, even when a baked LUT stood in for it.
- *RAW only* deletes the finished file and sets `wantsFinished` to false. `settings.finishesPhotos` decides what new photos get.
- `FakeCamera.setPhotoStep { }` makes a fake photo wait, fail or come out differently.

WP-32 added the developing of photos:

- `model.photoFinisher` is the only `PhotoFinisher`, and `model.photoFiles` the only `PhotoFiles`. `PhotoModel` calls `start(report:)` once at launch. After saving a photo or changing its look in the sidecar with `photoFiles.change`, call `photoChanged(_:)`. It pauses by itself.
- `photoFinisher.isBusy` is a `Broadcaster<Bool>`: true while photos wait or are being developed. WP-41 waits for false.
- `TakeName.finished(lookID:existing:ending:)` takes an ending for JPEG.

WP-26 added the Camera Control button, all of it in `App/Capture/CameraControls.swift`:

- `CameraButtonModel` passes the button's actions on to `CameraModel`, `MainScreenModel.select(_:)` and `LooksModel.apply(_:)`, and sends the list of looks to the camera after every change. Nobody has to tell it about a new look.
- `CaptureEngine.configure` calls `configureButton` inside its configuration block. A new layout needs nothing more. A camera without a session, like the fake one, doesn't conform to `CameraButtonHosting` and has no button.

WP-24 added the modes and the framing guides:

- `model.settings.framingGuides`: none, one or two guides. `framingGuides.main` is the one for `TakePlan.framing`, `.none` when all are off. `FramingGuide.frame(in:)` places a guide on the screen, and `rect(width:height:)` crops pixels.
- `ModeOffer.list(_:)` groups the video modes of a lens, and `model.choose(_ mode:)` switches to one from a sheet. It closes the sheet, because the banner is under it.
- `VideoCodec.usesProStorage` says where a take inside the phone goes: ProRes into the reserved space, HEVC into the app’s folder.
- `ChoiceChip`: one of a few short choices in a line.

WP-25 added the take flow. What later packages rely on:

- `TakeCoordinator` is the only code that calls `startRecording` and `stopRecording` on the camera for takes of the person. The test bench may call them itself while `takes.status` is `.idle`.
- `FinishModel.takeFinished(_:)` gets a `LibraryTake` after each take that has a picture and a file, and at launch for takes that were recovered after a crash. `LibraryTake` has the movie, the finished copies, `plan` and `result`. The whole record, with exposures and calibration, is in the file `sidecar`.
- A finished copy that isn’t complete yet needs a name that starts with a dot. The library leaves hidden files out. Call `takes.reload()` when a copy is done, and not during a take.
- `AppEnvironment.takeTools` holds what tests replace: the free space and the length of a movie.
- `FakeCamera.endTake(reason:)` ends a take the way heat or a call do, and `loseTake()` leaves it without a result.

WP-41 added the finished copies:

- `FinishModel`: `queue`, `runningID`, `progress`, `hold` (why it waits), `add(_:look:preset:crops:)` for a copy by hand, `reasonAgainst(_:)` for a take that can’t have one, `remove`, `tryAgain`. `AppModel` tells it when the app comes and goes.
- `FinishWork.make(_:gate:report:)` makes one copy, and `FinishRenderer` its frames. A `FinishGate` holds or stops it from any queue. `Finish.metal` reads the look in `finishLight`. The seed is in `FinishJob`.
- `FinishColour` in `CamCore/Finish` has the colors of a finished file, and `FinishColour.gamma` is the one constant.
- `takes.hasLoaded` is true once the library was read for the first time.
- `AppSettings.finishPreset`, `cropsFinishedCopies`, and `rawUnreadableIOSBuild`, the iOS build that couldn’t read ProRes RAW.

WP-40 put one `LiveLookPipeline` in both look places:

- `model.lookConditions` tells it the phone’s heat, the focal length for the vignette, and `AppSettings.usesFilmEngineLive`. With that setting off, film looks use their LUTs in the preview. Bench check 14 sets it.
- `step` says how far the look is simplified right now.
- A finished copy makes its own: `LiveLookPipeline(cube: CubeRenderer(…), film: FilmEngine.makeRenderer(.finish), quality: .finish)`. Call `update(LiveLookConditions(focalLength35: …))` with the take’s `stop`, or the vignette is that of 24 mm. It never simplifies. Its `output` needs the usages `.renderTarget` and `.shaderWrite`.
- `renderStill` passes a photo on to the engine or to `CubeRenderer`.

WP-42 added the sliders and the saved looks:

- `looks`, `videoLook`, `photoLook` and `active` always have the moved sliders in them. Pass such a look on as it is, to a take, a photo or a job.
- Sliders: `move(_:to:)` while a finger drags, `endMove()` when it lifts, `reset(_:)`, `resetAll()`, `value(of:)`, `isChanged(_:)`. `LookSlider` in `CamCore/Looks` has names, ranges and steps, and `look[.grain]` reads or sets one. Moved sliders are kept in `AppSettings.lookChanges` by look ID, for video and photo together.
- `saved` holds the looks tony saved, with IDs that start with `mine.`. `saveAsNew(_:name:)`, `saveChanges(of:)`, `rename(_:to:)` and `delete(_:)` change them. The last two also take the look of an imported LUT.
- While `isComparing`, the live picture is the normal view. `prompt` opens the questions of the editor.
- `CubeRenderer.renderStill` applies `effects` to photos. The version with `focalLength35:` gives the vignette of that lens, the one of `LookRendering` that of 24 mm.
- `LookChip(name:isActive:isChanged:action:)` is one look in a strip.

WP-53 added gate weave and the anamorphic lens:

- `model.desqueeze` is how much the live picture is stretched right now, always 1 in photo mode. `model.scopes.desqueeze` is the lens that was chosen, kept in `AppSettings.desqueeze`.
- `TakePlan.desqueeze` is the same for a take. A recorder that writes a clean file ignores it. One that writes a finished picture, such as WP-51, has to stretch it: `Anamorphic.width(_:stretchedBy:)` gives the width, and a `LiveLookPipeline` with an output of that width does the rest.
- `GateWeave(look:seed:)` is nil when nothing moves. `shift(at:)` is where the picture has gone.

WP-50 added takes whose pictures the app makes itself:

- `OwnLogRecorder(maker:settings:storage:)` records what a `TakeFrameMaking` draws. That one names the camera frames it wants (`input`), gives the size and `videoSettings` in `prepare(for:)`, and encodes one picture into a command buffer in `encode(_:into:commands:)`. It has to attach the color tags to the picture.
- `AppSettings.ownLogOffer` says whether our own Log may be used, and `allows(_:lens:)` answers for one mode.
- `VideoMode.isTooHot(at:)` says when heat ends a take, and `VideoMode.note` is a sentence for the mode sheet.
- `Recorders.factory` also needs the `CalibrationStore`.

WP-51 added takes with the look in the file:

- `model.baked` (`BakedLookModel`) has the switch. `isOn` belongs to the current mode, and `isReady` says whether the next take gets its look.
- `model.takes.bakesLook` is true while the next or running take is such a one. `bakedLook` is the look of the running one, and the preview shows it.
- `TakePlan.fileWidth` is the width of the file, stretched if the look is baked in. `playerStretch` is what a player still has to add. `isTooHot(at:)` knows the look, so use it instead of the mode’s for a running take.
- `FinishPasses` turns a look’s linear light into the two planes of a Rec.709 file. Finished copies use it too.
- A `TakeFrameMaking` that throws `RecordError.cannotKeepUp` ends the take at once and keeps the file.
- `Recorders.factory` also needs `LUTFiles`.

WP-52 added recording to a drive:

- `model.drive` (`ExternalDriveModel`) knows the connected drive. `place(for:)` says where a take of a mode goes, and `modes(of:)` what can be chosen right now. Use it instead of `capabilities.videoModes` wherever a person picks a mode.
- `LibraryTake.drive` is set for a take on a drive. Its `movie` is then no file. `FinishModel.takeFinished` never gets such a take. Leave them out wherever a movie is read.
- `TakePlan.usesProStorage` is false on a drive, also for ProRes. `TakeSidecar.drive` tells the two apart.
- `VideoMode.needsDrive`: ProRes above 30 frames a second.

`AppModel` itself does four things: starts and stops the camera with the scene phase, turns the models into one `PreviewSettings` value whenever something changes, hands frames to the preview and scopes, and shows one error banner.

### Where parts are connected

WP-01 writes both files. Who changes which line is in the *Plugging in* table of the Overview.

```swift
// App/AppEnvironment.swift
struct AppEnvironment: Sendable {
    var folders: AppFolders
    var settings: SettingsStore
    var camera: any CameraControlling
    var recorderFactory: RecorderFactory
    var proStorage: any ProStorageProviding
    var drives: any ExternalDriveProviding
    var preview: any PreviewRendering
    var cubeLooks: (any LookRendering)?   // LUTs
    var filmLooks: (any LookRendering)?   // the same LiveLookPipeline as cubeLooks, since WP-40
    var fakeParts: [String]               // names of parts that are still fake, empty in the finished app
    var takeTools = TakeTools()           // free space and movie lengths, which tests replace
    @MainActor static func current() -> AppEnvironment   // fake() in the Simulator and with --fake-camera, else live()
    @MainActor static func live() -> AppEnvironment
    /// Fakes the camera, the recorder and Pro Video Storage. Everything else is the real part here too, once it exists.
    /// Without `folders` it starts empty in a temporary place, so tests never see each other's settings.
    @MainActor static func fake(folders: AppFolders = .temporary()) -> AppEnvironment
}

// App/UI/Main/MainSlots.swift: every place on the main screen that another package fills.
@MainActor enum MainSlots {
    @ViewBuilder static func picture(_ model: AppModel) -> some View { EmptyView() }
    @ViewBuilder static func dial(_ model: AppModel) -> some View { EmptyView() }
    @ViewBuilder static func looksButton(_ model: AppModel) -> some View { EmptyView() }
    @ViewBuilder static func looksSheet(_ model: AppModel) -> some View { EmptyView() }
    @ViewBuilder static func lookEditor(_ model: AppModel) -> some View { EmptyView() }
    @ViewBuilder static func overlays(_ model: AppModel, layout: MainLayout) -> some View { EmptyView() }   // over `layout.picture`
    @ViewBuilder static func modes(_ model: AppModel) -> some View { EmptyView() }
    @ViewBuilder static func library(_ model: AppModel) -> some View { EmptyView() }
    @ViewBuilder static func photos(_ model: AppModel) -> some View { EmptyView() }          // the viewer, WP-31
    @ViewBuilder static func photoControls(_ model: AppModel) -> some View { EmptyView() }   // strip above the shutter
    @ViewBuilder static func photoThumbnail(_ model: AppModel) -> some View { EmptyView() }  // under the looks button
    @ViewBuilder static func blockedActions(_ model: AppModel) -> some View { EmptyView() }  // what to do when recording is off
    @ViewBuilder static func drawerRows(_ model: AppModel) -> some View { EmptyView() }
    @ViewBuilder static func settingsRows(_ model: AppModel) -> some View { EmptyView() }
}
```

## Fakes

WP-01 also writes `FakeCamera`, `FakeRecorder` and `FakeProStorage` in `App/Support/Fakes/`. The launch argument `--fake-camera` selects them, and the Simulator always does because it has no camera. FakePreview only counts frames. Since WP-12 only tests use it, because the real preview runs in the Simulator too. `FakeCamera` publishes 24 frames a second of a synthetic Apple Log 2 frame in `x420`: a ramp from code 0 to 1, a red patch above the clip level, a patch a sixth of a stop under clip, and a frame counter drawn as 24 black or white squares. `FakePattern` holds the place and the exact 10-bit value of each patch, so tests compare with it and never with typed-in numbers. `FakeCamera.simulate { $0.phase = .needsPermission }` sets any state for a screenshot, and its `supportsExposure` closure plays a phone that refuses a mix.
