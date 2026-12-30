import CamCore
import SwiftUI
import Testing
import UIKit
@testable import ProCam

@MainActor private func makeModel() -> (model: AppModel, camera: FakeCamera) {
    let camera = FakeCamera()
    var environment = AppEnvironment.fake()
    environment.camera = camera
    return (AppModel(environment: environment), camera)
}

@MainActor private func makeRunningModel() async throws -> (model: AppModel, camera: FakeCamera) {
    let made = makeModel()
    made.model.sceneChanged(to: .active)
    try await eventually { made.model.camera.snapshot.phase == .running }
    return made
}

@MainActor private func change(_ made: (model: AppModel, camera: FakeCamera),
                               _ change: (inout CameraSnapshot) -> Void) async throws {
    made.camera.simulate(change)
    var wanted = CameraSnapshot()
    for await now in await made.camera.snapshots() { wanted = now; break }
    try await eventually { made.model.camera.snapshot == wanted }
}

@MainActor @Test func theCardExplainsEachState() {
    var snapshot = CameraSnapshot()
    #expect(CameraNotice(snapshot) == nil)
    snapshot.phase = .needsPermission
    #expect(CameraNotice(snapshot) == .noPermission)
    snapshot.phase = .failed("No camera")
    #expect(CameraNotice(snapshot) == .unsupported("No camera"))
    snapshot.capabilities = FakeCamera.capabilities(of: .wide24)
    #expect(CameraNotice(snapshot) == .failed("No camera"))
    snapshot.thermal = .shutdown
    #expect(CameraNotice(snapshot) == .tooHot(isCameraOff: true))
    snapshot.phase = .running
    snapshot.thermal = .critical
    #expect(CameraNotice(snapshot) == .tooHot(isCameraOff: false))
    snapshot.thermal = .serious
    #expect(CameraNotice(snapshot) == nil)
}

@MainActor @Test func theRecordButtonSaysWhyItIsOff() async throws {
    let made = try await makeRunningModel()
    let model = made.model
    defer { model.sceneChanged(to: .background) }
    #expect(model.screen.recordState == .ready)
    model.takes.blockedReason = "Preparing storage"
    #expect(model.screen.recordState == .blocked("Preparing storage"))
    model.screen.pressRecord()
    #expect(model.banner.message?.text == "Preparing storage")
    // A running take can always be stopped, whatever else is wrong.
    model.takes.status = .recording(seconds: 1, dropped: 0)
    #expect(model.screen.recordState == .recording)
    model.takes.status = .finishing
    #expect(model.screen.recordState == .busy)
    model.takes.status = .idle
    model.takes.blockedReason = nil
    try await change(made) { $0.thermal = .critical }
    #expect(model.screen.recordState == .blocked("The phone is too hot."))
}

@MainActor @Test func modeAndLensAreLockedDuringATake() async throws {
    let model = try await makeRunningModel().model
    defer { model.sceneChanged(to: .background) }
    model.takes.status = .recording(seconds: 1, dropped: 0)
    model.screen.show(photo: true)
    #expect(model.banner.message?.text == "The mode can't change during a take.")
    model.screen.openModes()
    #expect(model.screen.sheet == nil)
    model.screen.select(.mm100)
    #expect(model.banner.message?.text == "The lens can't change during a take.")
    model.screen.select(.mm48)
    try await eventually { model.camera.snapshot.stop == .mm48 }
    #expect(!model.screen.isPhoto)
}

@MainActor @Test func theSwitchGoesToPhotoAndBack() async throws {
    let model = try await makeRunningModel().model
    defer { model.sceneChanged(to: .background) }
    let video = model.camera.snapshot.mode
    model.settings.defaultPhotoMode = .heif48
    model.screen.show(photo: true)
    try await eventually { model.camera.snapshot.mode == .photo(.heif48) }
    model.screen.show(photo: false)
    try await eventually { model.camera.snapshot.mode == video }
}

@MainActor @Test func holdingLocksTheFocusUntilSomethingElseMovesIt() async throws {
    let made = try await makeRunningModel()
    let model = made.model, focus = model.screen.focus
    defer { model.sceneChanged(to: .background) }
    focus.tap(at: CGPoint(x: 0.2, y: 0.3), camera: UnitPoint2(x: 0.8, y: 0.7))
    try await eventually { model.camera.snapshot.focus == .point(UnitPoint2(x: 0.8, y: 0.7)) }
    #expect(focus.box == FocusModel.Box(place: CGPoint(x: 0.2, y: 0.3)))

    focus.hold(at: CGPoint(x: 0.5, y: 0.5), camera: UnitPoint2(x: 0.5, y: 0.5))
    try await eventually { focus.box?.isLocked == true && model.camera.snapshot.focus == .manual(0.7) }
    focus.focusChanged(to: .manual(0.7))
    #expect(focus.box?.isLocked == true)
    focus.focusChanged(to: .manual(0.4))
    #expect(focus.box == nil)
}

/// True once the live picture has its stand-in image, see `CameraUIView`, and that is of the screen as it stands now.
@MainActor private func showsPicture(_ view: UIView) -> Bool {
    if view is CameraUIView {
        return view.subviews.contains { sub in
            guard let size = (sub as? UIImageView)?.image?.size else { return false }
            return (size.height > size.width) == (view.bounds.height > view.bounds.width)
        }
    }
    return view.subviews.contains { showsPicture($0) }
}

/// Shows the screen, or `other`, in a window of its own and adds a picture of it to the test result.
@MainActor func screenshot(_ model: AppModel, _ name: String,
                                   orientation: UIInterfaceOrientationMask = .landscapeRight,
                                   other: AnyView? = nil) async throws {
    func scene() -> UIWindowScene? { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first }
    try await eventually { scene() != nil }
    let windowScene = try #require(scene())
    let window = UIWindow(windowScene: windowScene)
    window.rootViewController = UIHostingController(rootView: other ?? AnyView(MainScreen(model: model).preferredColorScheme(.dark)))
    window.isHidden = false
    defer {
        window.isHidden = true
        window.rootViewController = nil
    }
    windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: orientation))
    // The app starts upright, and on a busy Mac its first turn takes longer than a second.
    try await eventually { (window.bounds.height > window.bounds.width) == (orientation == .portrait) }
    try await Task.sleep(for: .seconds(1))      // the opening animations
    model.turner.refresh()
    // On a busy Mac the first picture can take longer than that, and the screenshot would show a black one.
    if other == nil, model.camera.snapshot.phase == .running, model.camera.snapshot.layout != .movieFile,
       model.screen.sheet == nil {       // a sheet covers the picture
        try await eventually { showsPicture(window) }
    }
    let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
    }
    let data = try #require(image.pngData())
    Attachment.record([UInt8](data), named: "main-\(name).png")
}

@MainActor private func takeScreenshotsUpright() async throws {
    let model = try await makeRunningModel().model
    defer { model.sceneChanged(to: .background) }
    try await eventually { model.takes.secondsLeft != nil }
    model.scopes.showsHistogram = true
    model.scopes.showsGrid = true
    model.scopes.level.show(gravityX: 0.05, y: -1, z: 0, turn: .upright)
    model.settings.framingGuides = [.r239]
    try await screenshot(model, "upright", orientation: .portrait)
    model.scopes.showsGrid = false
    model.settings.framingGuides = []
    model.dial.tap(.whiteBalance)
    model.banner.show("48 mm is a crop, and open gate always records the whole sensor.")
    try await screenshot(model, "upright-dial-and-banner", orientation: .portrait)
    model.dial.tap(.whiteBalance)
    model.banner.dismiss()
    model.screen.panel = .looks
    try await screenshot(model, "upright-looks", orientation: .portrait)
    model.screen.panel = nil
    model.screen.isDrawerOpen = true
    try await screenshot(model, "upright-drawer", orientation: .portrait)
    model.screen.isDrawerOpen = false
    model.screen.sheet = .settings
    try await screenshot(model, "upright-settings", orientation: .portrait)
    model.screen.sheet = nil
    model.screen.toggleClean()
    try await screenshot(model, "upright-hidden", orientation: .portrait)
    model.screen.toggleClean()
    model.screen.show(photo: true)
    try await eventually { model.screen.isPhoto }
    try await screenshot(model, "upright-photo", orientation: .portrait)
}

@MainActor @Test func hidingTheControlsAlsoClosesWhatIsOpen() {
    let screen = makeModel().model.screen
    screen.isDrawerOpen = true
    screen.panel = .looks
    screen.toggleClean()
    #expect(screen.isClean && !screen.isDrawerOpen && screen.panel == nil)
    screen.toggleClean()
    #expect(!screen.isClean)
}

@MainActor @Test func screenshotsOfTheMainScreen() async throws {
    let made = try await makeRunningModel()
    let model = made.model
    try await eventually { model.takes.secondsLeft != nil }
    try await screenshot(model, "idle")
    try await screenshot(model, "idle-turned", orientation: .landscapeLeft)

    model.screen.focus.tap(at: CGPoint(x: 0.6, y: 0.5), camera: UnitPoint2(x: 0.6, y: 0.5))
    model.banner.show("48 mm is a crop, and open gate always records the whole sensor.")
    try await screenshot(model, "focus-and-banner")
    model.screen.focus.clear()
    model.banner.dismiss()

    model.dial.tap(.iso)
    try await screenshot(model, "dial-auto")
    for control in DialControl.allCases { model.dial.toggleAuto(control) }
    try await eventually { DialControl.allCases.allSatisfy { !model.dial.isAuto($0) } }
    model.dial.tap(.shutter)
    try await screenshot(model, "dial-manual")
    model.dial.tap(.whiteBalance)
    try await screenshot(model, "dial-white-balance")
    model.dial.tap(.whiteBalance)
    for control in DialControl.allCases { model.dial.toggleAuto(control) }

    model.takes.status = .recording(seconds: 12.34, dropped: 0)
    try await screenshot(model, "recording")
    model.screen.toggleClean()
    model.takes.status = .recording(seconds: 12.34, dropped: 2)
    try await screenshot(model, "hidden-recording")
    model.takes.status = .idle
    try await screenshot(model, "hidden")
    model.screen.toggleClean()
    let storage = try #require(model.environment.proStorage as? FakeProStorage)
    storage.use(bytes: storage.state.remainingBytes - 1_500_000_000)
    try await eventually { model.takes.blockedReason != nil }
    try await screenshot(model, "blocked")
    await model.takes.refillByHand()
    #expect(model.takes.blockedReason == nil)

    model.screen.isDrawerOpen = true
    try await screenshot(model, "drawer")
    model.screen.isDrawerOpen = false

    model.screen.sheet = .settings
    try await screenshot(model, "settings")
    model.screen.sheet = nil

    model.scopes.showsHistogram = true
    model.scopes.showsGrid = true
    model.scopes.level.show(gravityX: -1, y: -0.05, z: 0, turn: .homeRight)
    try await screenshot(model, "scopes")
    model.scopes.showsFalseColour = true
    model.scopes.level.show(gravityX: -1, y: 0, z: 0, turn: .homeRight)
    try await screenshot(model, "scopes-false-color")

    model.screen.show(photo: true)
    try await eventually { model.screen.isPhoto }
    try await screenshot(model, "photo-scopes")
    model.scopes.showsHistogram = false
    model.scopes.showsGrid = false
    model.scopes.showsFalseColour = false
    try await screenshot(model, "photo")
    model.screen.show(photo: false)
    try await eventually { !model.screen.isPhoto }

    try await change(made) { $0.layout = .movieFile }
    try await screenshot(model, "basic-preview")
    try await change(made) { $0.thermal = .critical }
    try await screenshot(model, "too-hot")
    try await change(made) {
        $0.thermal = .nominal
        $0.phase = .needsPermission
    }
    try await screenshot(model, "no-permission")
    try await change(made) { $0.phase = .interrupted("Another app is using the camera.") }
    try await screenshot(model, "interrupted")
    model.sceneChanged(to: .background)
    try await takeScreenshotsUpright()
    try await takeScreenshotsOfTheLooks()
    try await takeScreenshotOfTheLibrary()
    try await takeScreenshotsOfTheGuides()
    try await takeScreenshotsOfTheBakedLook()
    try await takeScreenshotsOfPhotoMode()
}

@MainActor @Test func theScreenTurnsWithThePhone() {
    #expect(ScreenTurner.mask(for: .upright, hold: .free) == .portrait)
    #expect(ScreenTurner.mask(for: .homeLeft, hold: .free) == .landscapeLeft)
    #expect(ScreenTurner.mask(for: .homeRight, hold: .free) == .landscapeRight)
    // The calibration and the phone test stay sideways, and a take stays as it began.
    #expect(ScreenTurner.mask(for: .upright, hold: .sideways) == .landscapeRight)
    #expect(ScreenTurner.mask(for: .homeLeft, hold: .sideways) == .landscapeLeft)
    #expect(ScreenTurner.mask(for: .homeLeft, hold: .asItIs) == nil)
    #expect(ScreenTurner.mask(for: nil, hold: .free) == .allButUpsideDown)
}
