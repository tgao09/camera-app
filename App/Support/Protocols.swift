import Foundation
import AVFoundation
import CamCore
import CoreVideo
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
    var steadiness = Steadiness.off       // what was asked for
    var isSteadied = false                // whether iOS steadies the recorded frames now. Never in RAW and photos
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
    /// Off for the test bench and the calibration, which measure what the sensor saw.
    func set(steadiness: Steadiness) async throws
    func setConsumers(_ consumers: [any FrameConsumer])
    /// `url` is the final place of the file. WP-25 picks it, or iOS does on an external drive (WP-52).
    func startRecording(_ plan: TakePlan, to url: URL) async throws
    func stopRecording(reason: String) async throws -> TakeResult
    /// `turn` is how the screen shows the picture. nil = as gravity says.
    func capturePhoto(_ mode: PhotoMode, turn: ScreenTurn?) async throws -> CapturedPhoto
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
/// later by OwnLogRecorder and BakedLookRecorder. RecorderFactory picks one for each take.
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
    /// Why the last refill didn't work, in iOS's words. nil = it did, or there was none.
    var refillProblem: String? { get }
    @MainActor func openSettings()
}

extension ProStorageProviding {
    var refillProblem: String? { nil }
}

/// Everything the preview needs to draw. AppModel builds it, PreviewRenderer applies it to the next frame.
struct PreviewSettings: Sendable, Equatable {
    var look: Look?                       // nil = normal view
    var calibration: LensCalibration?     // nil hides the zebras
    var showsZebras = true
    var showsFalseColour = false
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
    /// linear Display P3, as wide as the photo, exactly `rows.count` high, and with the usage `.renderTarget`. Returns when the GPU is done.
    func renderStill(input: any MTLTexture, look: Look, rows: Range<Int>, output: any MTLTexture, seed: UInt32) throws
}
