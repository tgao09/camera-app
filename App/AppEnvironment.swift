import Foundation

/// The parts the app is made of. The package that builds a real part puts it into `live()` here.
struct AppEnvironment: Sendable {
    var camera: any CameraControlling
    var recorderFactory: RecorderFactory
    var proStorage: any ProStorageProviding
    var preview: any PreviewRendering
    var cubeLooks: (any LookRendering)?   // nil until WP-22
    var filmLooks: (any LookRendering)?   // nil until WP-30
    /// Names of parts that are still fake, shown in red on a real phone. Empty in the finished app.
    var fakeParts: [String]

    /// The Simulator has no camera, so it always gets the fake one.
    @MainActor static func current() -> AppEnvironment {
        #if targetEnvironment(simulator)
        return fake()
        #else
        return CommandLine.arguments.contains("--fake-camera") ? fake() : live()
        #endif
    }

    @MainActor static func live() -> AppEnvironment {
        let storage = FakeProStorage()
        let recorderFactory: RecorderFactory = { _, _ in FakeRecorder(storage: storage) }
        return AppEnvironment(
            camera: FakeCamera(recorderFactory: recorderFactory),
            recorderFactory: recorderFactory,
            proStorage: storage,
            preview: FakePreview(),
            cubeLooks: nil,
            filmLooks: nil,
            fakeParts: ["camera", "recorder", "Pro Video Storage", "preview"])
    }

    /// Fakes the camera, the recorder and Pro Video Storage. Everything else is the real part here too, once it exists.
    @MainActor static func fake() -> AppEnvironment {
        let storage = FakeProStorage()
        let recorderFactory: RecorderFactory = { _, _ in FakeRecorder(storage: storage) }
        return AppEnvironment(
            camera: FakeCamera(recorderFactory: recorderFactory),
            recorderFactory: recorderFactory,
            proStorage: storage,
            preview: FakePreview(),
            cubeLooks: nil,
            filmLooks: nil,
            fakeParts: ["camera", "recorder", "Pro Video Storage", "preview"])
    }
}
