import CamCore
import Foundation
import Observation
import SwiftUI
import UIKit

/// The one line at the top of the screen for errors and warnings. Any model may show a message here.
@MainActor @Observable final class BannerModel {
    /// One thing to do about the message, as a button beside it.
    struct Action {
        let title: String
        let run: @MainActor () -> Void
    }
    struct Message: Equatable, Identifiable {
        let id = UUID()
        var text: String
        var staysUntilTapped: Bool
        var action: Action?
        static func == (one: Message, other: Message) -> Bool { one.id == other.id }
    }
    private(set) var message: Message?

    func show(_ text: String, staysUntilTapped: Bool = false, action: Action? = nil) {
        message = Message(text: text, staysUntilTapped: staysUntilTapped, action: action)
    }
    func show(_ error: any Error) {
        Log.error(.app, "shown to the person", ["error": "\(error)"])
        show(error.localizedDescription)
    }
    func dismiss() { message = nil }
}

/// The only object the screens read. Each feature has its own small model, filled by the package that owns it.
@MainActor @Observable final class AppModel {
    @ObservationIgnored let environment: AppEnvironment
    let banner: BannerModel
    let settings: SettingsModel
    let camera: CameraModel
    let dial: DialModel
    let drive: ExternalDriveModel
    let takes: TakesModel
    let looks: LooksModel
    let baked: BakedLookModel
    let calibration: CalibrationModel
    let photo: PhotoModel
    let modeFade: ModeFade
    let scopes: ScopesModel
    let finish: FinishModel
    let screen: MainScreenModel
    let report: ReportModel
    let bench: BenchRunner
    let turner = ScreenTurner()
    /// Names and writes photos. The only one, because it remembers the numbers of photos that aren't on disk yet.
    @ObservationIgnored let photoFiles: PhotoFiles
    /// Turns RAW photos into finished pictures.
    @ObservationIgnored let photoFinisher: PhotoFinisher

    /// Consumers that only listen for a while, such as a calibration run or the test bench.
    @ObservationIgnored private var guests: [any FrameConsumer] = []
    @ObservationIgnored private var wantsCamera = false
    /// The Camera Control button. nil with the fake camera.
    @ObservationIgnored private var cameraButton: CameraButtonModel?
    /// Camera calls run one after the other, so a quick trip to the background can't end with the camera off.
    @ObservationIgnored private var lastCameraCall: Task<Void, Never>?

    init(environment: AppEnvironment) {
        self.environment = environment
        let banner = BannerModel()
        self.banner = banner
        settings = SettingsModel(store: environment.settings)
        camera = CameraModel(camera: environment.camera, banner: banner)
        dial = DialModel(camera: camera)
        looks = LooksModel(library: LUTLibrary(folders: environment.folders), store: SavedLooks(folders: environment.folders),
                           files: LUTFiles(folders: environment.folders), settings: settings, camera: camera, banner: banner)
        let calibration = CalibrationModel(store: CalibrationStore(folders: environment.folders), banner: banner)
        self.calibration = calibration
        baked = BakedLookModel(settings: settings, camera: camera, looks: looks)
        drive = ExternalDriveModel(drives: environment.drives, settings: settings, camera: camera, banner: banner)
        takes = TakesModel(environment: environment, settings: settings, looks: looks, calibration: calibration,
                           drive: drive, baked: baked, banner: banner)
        photoFiles = PhotoFiles(folders: environment.folders)
        photoFinisher = PhotoFinisher(files: photoFiles, folders: environment.folders, settings: environment.settings,
                                      developer: PhotoDeveloper(files: LUTFiles(folders: environment.folders)))
        photoFinisher.follow(environment.camera)
        photo = PhotoModel(files: photoFiles, folders: environment.folders, camera: camera, looks: looks,
                           settings: settings, banner: banner, finisher: photoFinisher)
        modeFade = ModeFade(preview: environment.preview)
        scopes = ScopesModel(settings: settings)
        let finish = FinishModel(environment: environment, settings: settings, camera: camera, takes: takes,
                                 photosAreBusy: photoFinisher.isBusy, banner: banner)
        self.finish = finish
        takes.onFinished = { finish.takeFinished($0) }
        screen = MainScreenModel(camera: camera, takes: takes, photo: photo, settings: settings, banner: banner,
                                 fade: modeFade)
        report = ReportModel(environment: environment, calibration: calibration)
        let bench = BenchRunner(environment: environment, settings: settings, report: report.store)
        self.bench = bench
        report.filmEngineVersion = FilmEngine.version
        report.appLaunched()
        if environment.settings.wasReset { banner.show("The settings couldn’t be read and are back to their defaults.") }
        environment.preview.setLookRenderers(cube: environment.cubeLooks, film: environment.filmLooks)
        if let host = environment.camera as? any CameraButtonHosting {
            cameraButton = CameraButtonModel(host: host, camera: camera, dial: dial, looks: looks, screen: screen,
                                             takes: takes, calibration: calibration, bench: bench, banner: banner)
        }
        connectConsumers()
        followPreviewSettings()
        followLookConditions()
        bench.putBackView(on: self)
    }

    // MARK: Start and stop

    /// `.inactive` is ignored on purpose: Control Center and notifications cause it.
    func sceneChanged(to phase: ScenePhase) {
        switch phase {
        case .active:
            report.appBecameActive()
            bench.appBecameActive()
            photoFinisher.sceneChanged(isInFront: true)
            setCamera(running: true)
            finish.appBecameActive()
            Task { await looks.findDroppedFiles() }
        case .background:
            takes.appWentToBackground()     // before the camera ends the take
            bench.appWentToBackground()
            finish.appWentToBackground()
            photoFinisher.sceneChanged(isInFront: false)
            setCamera(running: false)
            report.appWentToBackground()
        default: break
        }
    }

    private func setCamera(running: Bool) {
        guard running != wantsCamera else { return }
        wantsCamera = running
        UIApplication.shared.isIdleTimerDisabled = running
        enqueue { camera in
            if running { await camera.start() } else { await camera.stop() }
        }
    }

    /// For the button on the screen that says the camera stopped.
    func restartCamera() {
        guard wantsCamera else { return }
        enqueue { camera in
            await camera.stop()
            await camera.start()
        }
    }

    private func enqueue(_ call: @escaping @Sendable (any CameraControlling) async -> Void) {
        let camera = environment.camera
        let previous = lastCameraCall
        lastCameraCall = Task {
            await previous?.value
            await call(camera)
        }
    }

    // MARK: Frames

    func addFrameConsumer(_ consumer: any FrameConsumer) {
        guests.append(consumer)
        connectConsumers()
    }

    func removeFrameConsumer(_ consumer: any FrameConsumer) {
        guests.removeAll { $0 === consumer }
        connectConsumers()
    }

    private func connectConsumers() {
        var consumers: [any FrameConsumer] = [environment.preview, modeFade.grabber, takes.consumer]
        if let scopes = scopes.consumer { consumers.append(scopes) }
        consumers += guests
        let all = consumers
        enqueue { camera in await camera.setConsumers(all) }
    }

    /// A take keeps the turn it began with. The calibration and the phone test are laid out for a phone held sideways.
    var screenHold: ScreenTurner.Hold {
        if screen.isTakeRunning { return .asItIs }
        return calibration.isOpen || bench.isOpen ? .sideways : .free
    }

    // MARK: What the preview shows

    var isPhotoMode: Bool {
        if case .photo = camera.snapshot.mode { true } else { false }
    }

    var previewSettings: PreviewSettings {
        PreviewSettings(look: looks.isComparing ? nil : isPhotoMode ? photo.look?.forPhotos : takes.bakedLook ?? looks.videoLook,
                        calibration: calibration.calibration(for: camera.snapshot.stop.lens),
                        showsZebras: scopes.showsZebras,
                        showsFalseColour: scopes.showsFalseColour)
    }

    /// Sends the settings now, and again after every change to anything they are made from.
    private func followPreviewSettings() {
        let current = withObservationTracking { previewSettings } onChange: { [weak self] in
            // Called just before the change, so the new value is read one step later.
            Task { @MainActor [weak self] in self?.followPreviewSettings() }
        }
        environment.preview.update(current)
    }

    var lookConditions: LiveLookConditions {
        // The vignette of a look in the file stays that of the start, also after a crop to 48 mm.
        let stop = takes.bakedLook == nil ? camera.snapshot.stop : takes.runningPlan?.stop ?? camera.snapshot.stop
        return LiveLookConditions(thermal: camera.snapshot.thermal, focalLength35: Double(stop.rawValue),
                                  usesEngine: settings.usesFilmEngineLive)
    }

    /// The same for what the live look needs besides the look itself.
    private func followLookConditions() {
        guard let looks = environment.filmLooks as? LiveLookPipeline else { return }
        let current = withObservationTracking { lookConditions } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.followLookConditions() }
        }
        looks.update(current)
    }
}
