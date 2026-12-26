import Foundation

/// The parts the app is made of. The package that builds a real part puts it into `live()` here.
struct AppEnvironment: Sendable {
    var folders: AppFolders
    var settings: SettingsStore
    var camera: any CameraControlling
    var recorderFactory: RecorderFactory
    var proStorage: any ProStorageProviding
    var preview: any PreviewRendering
    var cubeLooks: (any LookRendering)?   // LUTs
    var filmLooks: (any LookRendering)?   // nil in a build without the film engine
    /// Names of parts that are still fake, shown in red on a real phone. Empty in the finished app.
    var fakeParts: [String]
    /// Free space and movie lengths, which tests replace.
    var takeTools = TakeTools()

    /// The Simulator has no camera, so it always gets the fake one.
    @MainActor static func current() -> AppEnvironment {
        #if targetEnvironment(simulator)
        return fake(folders: .standard)
        #else
        return CommandLine.arguments.contains("--fake-camera") ? fake(folders: .standard) : live()
        #endif
    }

    @MainActor static func live() -> AppEnvironment {
        let folders = AppFolders.standard
        let settings = SettingsStore(folders: folders)
        let storage = ProStorage()
        let recorderFactory = Recorders.factory(settings: settings, storage: storage)
        return AppEnvironment(
            folders: folders,
            settings: settings,
            camera: CaptureEngine(settings: settings, storage: storage, recorderFactory: recorderFactory),
            recorderFactory: recorderFactory,
            proStorage: storage,
            preview: PreviewRenderer(),
            cubeLooks: CubeRenderer(files: LUTFiles(folders: folders)),
            filmLooks: FilmEngine.makeRenderer(.live),
            fakeParts: [])
    }

    /// Fakes the camera, the recorder and Pro Video Storage. Everything else is the real part here too, once it exists.
    /// Without `folders` it starts empty, so tests never see each other's settings.
    @MainActor static func fake(folders: AppFolders = .temporary()) -> AppEnvironment {
        let settings = SettingsStore(folders: folders)
        let storage = FakeProStorage()
        let recorderFactory: RecorderFactory = { _, _ in FakeRecorder(storage: storage) }
        return AppEnvironment(
            folders: folders,
            settings: settings,
            camera: FakeCamera(recorderFactory: recorderFactory),
            recorderFactory: recorderFactory,
            proStorage: storage,
            preview: PreviewRenderer(),
            cubeLooks: CubeRenderer(files: LUTFiles(folders: folders)),
            filmLooks: FilmEngine.makeRenderer(.live),
            fakeParts: ["camera", "recorder", "Pro Video Storage"])
    }
}
