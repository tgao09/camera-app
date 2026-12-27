import AVFoundation
import CamCore
import CoreMedia
import Foundation
import Observation
import QuartzCore

/// Plays one take. A Log take goes through the live view's renderer, so it looks the way it did while it was recorded.
/// Everything else is left to Apple's player: finished copies hold their look already, and only iOS can develop RAW.
@MainActor @Observable final class TakePlayer {
    let take: LibraryTake
    /// Clockwise, in quarter turns: how the phone was held.
    private(set) var turn = 0.0
    private(set) var duration: Double
    private(set) var seconds = 0.0
    private(set) var isPlaying = false
    private(set) var problem: String?
    /// What the picture is shown with. The movie itself stays Log.
    private(set) var look: Look?

    @ObservationIgnored let player: AVPlayer
    /// nil = Apple's player shows the picture.
    @ObservationIgnored let renderer: PreviewRenderer?
    @ObservationIgnored private let output: AVPlayerItemVideoOutput?
    @ObservationIgnored private var clock: DisplayClock?
    @ObservationIgnored private var lastFrame: CameraFrame?
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var isSeeking = false
    @ObservationIgnored private var nextSeek: Double?

    init(take: LibraryTake, environment: AppEnvironment) {
        self.take = take
        duration = take.result?.durationSeconds ?? 0
        look = take.plan?.look
        let item = AVPlayerItem(url: take.movie)
        if take.isCleanTake, let plan = take.plan, !plan.bakesLook, !plan.mode.isRAW, let output = Self.makeOutput() {
            item.add(output)
            self.output = output
            let renderer = PreviewRenderer()
            // Its own pipeline, because the live picture goes on behind the library.
            let looks = LiveLookPipeline(cube: CubeRenderer(files: LUTFiles(folders: environment.folders)),
                                         film: FilmEngine.makeRenderer(.live))
            looks.update(LiveLookConditions(focalLength35: Double(plan.stop.rawValue),
                                            usesEngine: environment.settings.value.usesFilmEngineLive))
            renderer.setLookRenderers(cube: looks, film: looks)
            renderer.update(PreviewSettings(look: plan.look, calibration: nil, showsZebras: false, desqueeze: plan.desqueeze))
            self.renderer = renderer
        } else {
            output = nil
            renderer = nil
        }
        player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
    }

    private static func makeOutput() -> AVPlayerItemVideoOutput? {
        // Wide color on, or iOS may turn the Log picture into an ordinary one before we get it.
        try? ObjC.catching("player video output") {
            AVPlayerItemVideoOutput(outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                AVVideoAllowWideColorKey: true,
            ])
        }
    }

    /// Seen at the next frame, also while the player stands still.
    func show(_ look: Look?) {
        self.look = look
        renderer?.update(PreviewSettings(look: look, calibration: nil, showsZebras: false, desqueeze: take.plan?.desqueeze ?? 1))
    }

    func open() async {
        guard clock == nil else { return }
        clock = DisplayClock { [weak self] in self?.tick() }
        do {
            let asset = AVURLAsset(url: take.movie)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw RecordError.noFrames }
            let (transform, range) = try await track.load(.preferredTransform, .timeRange)
            turn = (atan2(transform.b, transform.a) * 180 / .pi / 90).rounded() * 90
            if range.duration.seconds.isFinite { duration = range.duration.seconds }
        } catch {
            show(error)
            return
        }
        // The cover may be gone again by now.
        if clock != nil { play() }
    }

    func close() {
        player.pause()
        clock?.stop()
        clock = nil
        lastFrame = nil
    }

    // MARK: Controls

    func togglePlay() { if isPlaying { player.pause() } else { play() } }

    private func play() {
        guard duration > 0, seconds >= duration - 0.05 else { return player.play() }
        // At its end the player would pause again before it has gone back.
        Task {
            _ = await player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            if clock != nil { player.play() }
        }
    }

    /// While a finger moves, only the newest place counts.
    func seek(to wanted: Double) {
        seconds = wanted
        guard !isSeeking else {
            nextSeek = wanted
            return
        }
        isSeeking = true
        Task {
            _ = await player.seek(to: CMTime(seconds: wanted, preferredTimescale: 24_000), toleranceBefore: .zero, toleranceAfter: .zero)
            isSeeking = false
            if let next = nextSeek {
                nextSeek = nil
                seek(to: next)
            }
        }
    }

    // MARK: Frames

    /// Runs with the screen.
    private func tick() {
        ticks += 1
        let isMoving = player.timeControlStatus != .paused
        if isPlaying != isMoving { isPlaying = isMoving }
        if ticks.isMultiple(of: 6) {
            let now = player.currentTime().seconds
            if !isSeeking, now.isFinite, abs(now - seconds) > 0.01 { seconds = now }
            if player.currentItem?.status == .failed { show(player.currentItem?.error) }
        }
        guard let renderer else { return }
        if let frame = newFrame() {
            lastFrame = frame
            renderer.consume(frame)
        } else if ticks.isMultiple(of: 10), let lastFrame {
            // A still picture has to be drawn again when the look is ready or the view has a new size.
            renderer.consume(lastFrame)
        }
    }

    private func newFrame() -> CameraFrame? {
        guard let output else { return nil }
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        guard time.isNumeric, output.hasNewPixelBuffer(forItemTime: time),
              let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return nil }
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return nil }
        let info = FrameInfo(ptsSeconds: time.seconds, lens: take.plan?.stop.lens ?? .wide24, iso: 0, shutterSeconds: 0,
                             aperture: 0, infoIsFromFrame: false)
        // A Log file without tags is still a Log file: the app wrote it.
        return CameraFrame(sampleBuffer: sample, pixelBuffer: buffer, kind: .log2YCbCr,
                           colour: FrameColour(tagsOf: buffer, missing: .appleLog2), info: info)
    }

    func show(_ text: String) { if problem == nil { problem = text } }

    private func show(_ error: (any Error)?) {
        guard problem == nil else { return }
        Log.error(.files, "take not playable", ["file": take.movie.lastPathComponent, "error": "\(String(describing: error))"])
        show(take.plan?.mode.isRAW == true && take.isCleanTake
            ? "iOS can’t play this RAW take. The file is fine for an editor that reads ProRes RAW."
            : "This take can’t be played. \(error?.localizedDescription ?? "")")
    }
}

/// Calls back before every new picture of the screen. The display link keeps its target alive, so it doesn't get the player.
@MainActor private final class DisplayClock: NSObject {
    private let action: () -> Void
    private var link: CADisplayLink?

    init(_ action: @escaping () -> Void) {
        self.action = action
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick() { action() }

    func stop() {
        link?.invalidate()
        link = nil
    }
}
