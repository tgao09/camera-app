import CamCore
import Observation

/// The switch *Record the look into the file*, one for each kind of video. Off at every launch, because such a take has
/// no clean version.
@MainActor @Observable final class BakedLookModel {
    private var switchedOn: Set<VideoMode.Source> = []
    /// The one sentence about it, before the first use.
    var showsNote = false

    @ObservationIgnored private let settings: SettingsModel
    @ObservationIgnored private let camera: CameraModel
    @ObservationIgnored private let looks: LooksModel

    init(settings: SettingsModel, camera: CameraModel, looks: LooksModel) {
        self.settings = settings
        self.camera = camera
        self.looks = looks
    }

    private var mode: VideoMode? { camera.snapshot.mode?.video }

    /// RAW modes and our own Log have no switch.
    var isOffered: Bool { mode?.canBakeLook ?? false }

    /// The switch of the current mode.
    var isOn: Bool {
        get { mode.map { $0.canBakeLook && switchedOn.contains($0.source) } ?? false }
        set {
            guard let mode, mode.canBakeLook else { return }
            guard newValue else {
                switchedOn.remove(mode.source)
                return
            }
            switchedOn.insert(mode.source)
            if !settings.hasReadBakedLookNote { showsNote = true }
            // Or the first take would wait for the engine's shaders.
            if settings.usesFilmEngineLive { FilmEngine.warmUpForTakes() }
        }
    }

    func noteWasRead() {
        showsNote = false
        settings.hasReadBakedLookNote = true
    }

    /// Whether the next take gets its look into the file. Without a look, or without live frames, it's a clean one.
    var isReady: Bool { isOn && looks.videoLook != nil && camera.snapshot.layout == .singleStream }
}
