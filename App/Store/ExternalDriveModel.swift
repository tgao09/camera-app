import CamCore
import Observation

/// Where takes go, and what follows from a drive coming and going.
@MainActor @Observable final class ExternalDriveModel {
    private(set) var state: ExternalDriveState

    /// Called after every change of the drive. `TakesModel` listens here, so both see changes in the same order.
    @ObservationIgnored var onChange: @MainActor () -> Void = {}
    /// Set by `TakesModel`. During a take the mode can't change, and the take has its own message.
    @ObservationIgnored var isTakeRunning = false { didSet {
        guard !isTakeRunning else { return }
        announce()
        leaveDriveMode()
    } }

    @ObservationIgnored private let drives: any ExternalDriveProviding
    @ObservationIgnored private let settings: SettingsModel
    @ObservationIgnored private let camera: CameraModel
    @ObservationIgnored private let banner: BannerModel
    /// The mode that was already asked to give way, so a refusal isn't repeated every second.
    @ObservationIgnored private var left: VideoMode?
    /// The drive that the person knows takes go to. nil = the phone.
    @ObservationIgnored private var announced: String?

    /// iOS may need a moment after the launch to find a drive.
    private static let launchPatience = Duration.seconds(4)

    init(drives: any ExternalDriveProviding, settings: SettingsModel, camera: CameraModel, banner: BannerModel) {
        self.drives = drives
        self.settings = settings
        self.camera = camera
        self.banner = banner
        state = drives.state
        announced = usableID
        Task { [weak self] in
            for await new in drives.states() {
                guard let self else { return }
                self.receive(new)
            }
        }
        guard settings.recordPlace == .drive else { return }
        Task { [weak self] in
            try? await Task.sleep(for: Self.launchPatience)
            guard let self, self.settings.recordPlace == .drive, !self.state.isUsable, self.banner.message == nil else { return }
            self.banner.show("The drive isn’t connected. Takes go to the phone.")
        }
    }

    /// Takes go to the drive right now.
    var isInUse: Bool { settings.recordPlace == .drive && state.isUsable }

    func place(for mode: VideoMode) -> RecordPlace {
        .place(for: mode.codec, wanted: settings.recordPlace, hasDrive: state.isUsable)
    }

    /// What this lens offers, with the high frame rates while takes go to the drive.
    func modes(of capabilities: LensCapabilities?) -> [VideoMode] { capabilities?.videoModes(onDrive: isInUse) ?? [] }

    func refresh() { drives.refresh() }

    private func receive(_ new: ExternalDriveState) {
        guard new != state else { return }
        state = new
        // During a take this waits for its end.
        if !isTakeRunning { announce() }
        onChange()
        leaveDriveMode()
    }

    private var usableID: String? { state.isUsable ? state.drive?.id : nil }

    /// Says where takes go now, if that changed since the last time.
    func announce() {
        guard announced != usableID else { return }
        announced = usableID
        guard settings.recordPlace == .drive else { return }
        if let drive = state.drive, state.isUsable {
            banner.show((["Takes go to \(drive.name)."] + drive.warnings.map(\.text)).joined(separator: " "))
        } else {
            banner.show("The drive is gone. Takes go to the phone.")
        }
    }

    private func remember(_ place: RecordPlace) {
        // The caller changes the mode where that is needed, and nothing else may do it as well.
        left = videoMode
        settings.recordPlace = place
        onChange()
    }

    /// The choice in the drawer. The mode follows where the place takes only one kind of file.
    func choose(_ place: RecordPlace) async {
        guard !isTakeRunning else { return banner.show("This can’t change during a take.") }
        switch place {
        case .drive:
            guard state.drive != nil else { return banner.show("Connect a USB-C drive first.") }
            if state.access == .notAsked {
                await drives.requestAccess()
                // The answer may come here before it comes through the stream.
                receive(drives.state)
                guard !isTakeRunning else { return }
            }
            guard state.access == .allowed else {
                return banner.show("ProCam may not use the drive. Allow it in the Settings app.")
            }
            remember(.drive)
            if let warning = state.drive?.warnings.first { banner.show(warning.text) }
        case .fast:
            remember(.fast)
            if let mode = videoMode, !mode.codec.usesProStorage {
                await apply(FormatChoice.nearest(to: FormatChoice.standardMode(mode.source, rate: mode.rate, codec: mode.source == .ownLogOpenGate ? .proRes422HQ : settings.defaultVideoCodec), in: phoneModes))
            } else if let mode = videoMode, mode.needsDrive {
                await apply(FormatChoice.nearest(to: mode, in: phoneModes))
            }
        case .phone:
            guard let mode = videoMode, mode.codec.usesProStorage else { return remember(.phone) }
            guard let hevc = mode.hevcInstead(from: phoneModes) else {
                return banner.show("This lens offers no HEVC, and ProRes needs the fast space.")
            }
            remember(.phone)
            await apply(hevc)
        }
    }

    /// The place inside the phone that fits the mode.
    func chooseInsidePhone() async { await choose(videoMode?.codec.usesProStorage == false ? .phone : .fast) }

    /// A mode that only the drive can take gives way to the nearest one for the phone.
    func leaveDriveMode() {
        guard let mode = videoMode, mode.needsDrive, !isInUse else { return left = nil }
        guard !isTakeRunning, left != mode, let next = FormatChoice.nearest(to: mode, in: phoneModes) else { return }
        left = mode
        Task { await apply(next) }
    }

    private var videoMode: VideoMode? { camera.snapshot.mode?.video }
    private var phoneModes: [VideoMode] { camera.snapshot.capabilities?.videoModes ?? [] }

    private func apply(_ mode: VideoMode?) async {
        if let mode { await camera.apply(.video(mode)) }
    }
}
