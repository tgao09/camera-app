import CamCore
import CoreGraphics
import Observation

/// What the main screen has open, and what its own buttons do. Other packages open their places through it:
/// `model.screen.panel = .looks`, `model.screen.sheet = .library`.
@MainActor @Observable final class MainScreenModel {
    /// Takes the place of the dial at the bottom, so the picture stays visible.
    enum Panel: Equatable { case looks, lookEditor }
    /// Covers the screen.
    enum Sheet: String, Identifiable {
        case modes, library, photos, settings, fridge
        var id: Self { self }
    }

    enum RecordState: Equatable {
        case ready, recording, busy, blocked(String)
    }

    var isDrawerOpen = false
    /// Hides everything but the picture, the record button and what keeps a shot from being ruined. Not kept for the
    /// next launch, so nobody starts the app and misses its buttons.
    private(set) var isClean = false
    var panel: Panel?
    var sheet: Sheet?
    /// Where the picture is, in points of the whole screen, as the renderer draws it. nil = worked out from the mode.
    var pictureRect: CGRect?
    let focus: FocusModel

    @ObservationIgnored private let camera: CameraModel
    @ObservationIgnored private let takes: TakesModel
    @ObservationIgnored private let photo: PhotoModel
    @ObservationIgnored private let settings: SettingsModel
    @ObservationIgnored private let banner: BannerModel
    /// The mode to go back to from Photo.
    @ObservationIgnored private var lastVideoMode: VideoMode?
    /// And the other way round. The settings only decide the first one.
    @ObservationIgnored private var lastPhotoMode: PhotoMode?
    @ObservationIgnored private let fade: ModeFade
    /// Between a press and the first change of `takes.status`. Two flags, so a slow start can't block a stop.
    private var isStarting = false
    @ObservationIgnored private var isStopping = false
    /// Changes between video and photo that are still running. The shutter waits for them.
    private var modeChanges = 0

    init(camera: CameraModel, takes: TakesModel, photo: PhotoModel, settings: SettingsModel, banner: BannerModel,
         fade: ModeFade) {
        self.camera = camera
        self.takes = takes
        self.photo = photo
        self.settings = settings
        self.banner = banner
        self.fade = fade
        focus = FocusModel(camera: camera)
    }

    // MARK: State

    var isPhoto: Bool { camera.snapshot.mode?.isPhoto ?? false }

    /// From the tap on record until the file is closed. Mode and lens stay as they are for that long.
    var isTakeRunning: Bool {
        switch takes.status {
        case .arming, .recording, .finishing: true
        case .idle, .failed: isStarting
        }
    }

    var recordState: RecordState {
        switch takes.status {
        case .recording: return .recording
        case .arming, .finishing: return .busy
        case .idle, .failed: break
        }
        if let reason = CameraNotice(camera.snapshot)?.recordReason { return .blocked(reason) }
        guard camera.snapshot.phase == .running else { return .blocked("The camera isn't running.") }
        if modeChanges > 0 { return .busy }
        if let reason = isPhoto ? photo.blockedReason : takes.blockedReason { return .blocked(reason) }
        // The short pauses between two shots would only make the button flicker.
        if isPhoto, ![.ready, .pausing].contains(camera.snapshot.photoReadiness) { return .busy }
        return .ready
    }

    // MARK: Buttons

    /// The button on the screen, the volume buttons and a full press of Camera Control.
    func pressRecord() {
        switch recordState {
        case .busy:
            return
        case .blocked(let reason):
            banner.show(reason)
        case .recording:
            // A second quick press on stop must not start the next take.
            guard !isStopping else { return }
            isStopping = true
            Task {
                await takes.toggleRecording()
                isStopping = false
            }
        case .ready where isPhoto:
            guard camera.isCaptureReady else { return }
            Task { await photo.capture() }
        case .ready:
            // Two quick presses must not ask for two takes before the first one shows up in `status`.
            guard !isStarting else { return }
            isStarting = true
            Task {
                await takes.toggleRecording()
                isStarting = false
            }
        }
    }

    func select(_ stop: FocalStop) {
        let now = camera.snapshot
        guard stop != now.stop else { return }
        if let reason = lensBlockReason(stop, current: now.stop, mode: now.mode, isRecording: isTakeRunning) {
            banner.show(reason)
        } else {
            Task { await camera.select(stop) }
        }
    }

    func show(photo wantsPhoto: Bool) {
        guard let mode = camera.snapshot.mode, mode.isPhoto != wantsPhoto else { return }
        guard !isTakeRunning else { return refuseModeChange() }
        let capabilities = camera.snapshot.capabilities
        let change: @MainActor () async -> Void
        if wantsPhoto {
            if case .video(let video) = mode { lastVideoMode = video }
            let offered = capabilities?.photoModes ?? []
            guard let next = FormatChoice.nearest(to: lastPhotoMode ?? settings.defaultPhotoMode, in: offered) else {
                return banner.show("This lens offers no photo mode.")
            }
            change = { [photo] in await photo.apply(next) }
        } else {
            if case .photo(let photo) = mode { lastPhotoMode = photo }
            guard let next = videoMode(from: takes.drive.modes(of: capabilities)) else {
                return banner.show("This lens offers no video mode.")
            }
            change = { [camera] in await camera.apply(.video(next)) }
        }
        panel = nil
        modeChanges += 1
        Task {
            // The camera would wait for them too, but behind a picture that stands still.
            if photo.inProgress > 0 {
                banner.show("Finishing your last photo first.")
                await photo.finishShots()
            }
            let hasFrames = camera.snapshot.phase == .running && camera.snapshot.layout != .movieFile
            await fade.over(hasFrames: hasFrames) {
                await change()
                modeChanges -= 1
            }
        }
    }

    /// The last one used, then the default from the settings, then anything the lens offers.
    private func videoMode(from offered: [VideoMode]) -> VideoMode? {
        if let lastVideoMode, offered.contains(lastVideoMode) { return lastVideoMode }
        let sameSource = offered.filter { $0.source == settings.defaultVideoSource }
        return sameSource.first { $0.rate == settings.defaultFrameRate } ?? sameSource.first ?? offered.first
    }

    /// Starts with the newest photo, and stays there when another one arrives.
    func openPhotos() {
        photo.viewedID = photo.photos.first?.id
        sheet = .photos
    }

    func toggleClean() {
        isClean.toggle()
        guard isClean else { return }
        isDrawerOpen = false
        panel = nil
    }

    func openModes() {
        if isTakeRunning { refuseModeChange() } else { sheet = .modes }
    }

    /// It reads and moves files, and nothing may do that while the camera writes one.
    func openLibrary() {
        if isTakeRunning { banner.show("The library opens after the take.") } else { sheet = .library }
    }

    func refuseModeChange() { banner.show("The mode can't change during a take.") }

    func explainBasicPreview() {
        banner.show("This way of recording has no live frames for looks and exposure tools. The file isn't affected.")
    }
}
