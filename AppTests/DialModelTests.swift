import CamCore
import Foundation
import Synchronization
import Testing
@testable import ProCam

/// Counts what reaches the camera. It is asked once for every request that has a manual exposure value.
private final class RequestCounter: Sendable {
    private let list = Mutex<[ExposureRequest]>([])
    var requests: [ExposureRequest] { list.withLock { $0 } }
    func add(_ request: ExposureRequest) { list.withLock { $0.append(request) } }
}

@MainActor private struct Setup {
    let fake: FakeCamera
    let camera: CameraModel
    let dial: DialModel
    let counter: RequestCounter

    /// `accepts` stands in for a phone that refuses some mixes.
    init(accepts: @escaping @Sendable (ExposureRequest) -> Bool = { _ in true }) async throws {
        let counter = RequestCounter()
        fake = FakeCamera(supportsExposure: { request in
            counter.add(request)
            return accepts(request)
        })
        camera = CameraModel(camera: fake, banner: BannerModel())
        dial = DialModel(camera: camera)
        self.counter = counter
        let camera = camera, dial = dial
        try await eventually { camera.snapshot.readout != nil && dial.unavailableReason(.iris) == nil }
    }

    /// Entries to the right on the scale, which is a drag to the left.
    func drag(entries: Int, isFine: Bool = false) {
        for _ in 0..<abs(entries) { dial.drag(by: entries > 0 ? -9 : 9, isFine: isFine) }
    }
}

@MainActor @Test func aTapGivesTheDialAndASecondOneHidesIt() async throws {
    let setup = try await Setup()
    let dial = setup.dial
    #expect(dial.owner == nil && dial.scale == nil)
    dial.tap(.iso)
    #expect(dial.owner == .iso)
    dial.tap(.shutter)
    #expect(dial.owner == .shutter)
    try await Task.sleep(for: .milliseconds(350))
    dial.tap(.shutter)
    #expect(dial.owner == nil)
    #expect(setup.counter.requests.isEmpty)
}

@MainActor @Test func aDoubleTapSwitchesBetweenAutoAndManual() async throws {
    let setup = try await Setup()
    let dial = setup.dial, camera = setup.camera
    for (control, text) in [(DialControl.iris, "f/1.48"), (.shutter, "180°"), (.iso, "ISO 100"),
                            (.focus, "MF 0.70"), (.whiteBalance, "5600K")] {
        #expect(dial.isAuto(control))
        dial.tap(control)
        dial.tap(control)
        #expect(!dial.isAuto(control))
        #expect(dial.owner == control)
        #expect(dial.text(control) == text)
    }
    try await eventually {
        camera.snapshot.exposure.isFullyManual && camera.snapshot.focus == .manual(0.7)
            && camera.snapshot.whiteBalance == .manual(kelvin: 5600, tint: 0)
    }
    for control in DialControl.allCases {
        dial.tap(control)
        dial.tap(control)
    }
    try await eventually {
        camera.snapshot.exposure == ExposureRequest() && camera.snapshot.focus == .continuous
            && camera.snapshot.whiteBalance == .auto && DialControl.allCases.allSatisfy { dial.isAuto($0) }
    }
}

@MainActor @Test func aDragReachesTheValueUnderTheMark() async throws {
    let setup = try await Setup()
    let dial = setup.dial, camera = setup.camera
    dial.tap(.iso)
    let scale = try #require(dial.scale)
    let start = Int(dial.position)
    #expect(scale.entries[start].label == "100")
    dial.beginDrag()
    setup.drag(entries: 3)
    #expect(dial.text(.iso) == "ISO 200")
    #expect(dial.tick == DialModel.Tick(count: 3, isMajor: true))
    // Two fingers need four times the way, and lifting one of them doesn't change the speed.
    dial.drag(by: -18, isFine: true)
    dial.drag(by: -18, isFine: false)
    #expect(dial.position == Double(start + 4))
    dial.endDrag(velocity: 0)
    try await eventually { camera.snapshot.exposure.iso == .manual(scale.entries[start + 4].value) }
    #expect(dial.position == Double(start + 4))
}

@MainActor @Test func aFlickRunsOnAndStopsOnAnEntry() async throws {
    let setup = try await Setup()
    let dial = setup.dial, camera = setup.camera
    dial.tap(.focus)
    let start = dial.position
    dial.beginDrag()
    dial.endDrag(velocity: 960)     // about 107 entries a second towards near
    try await eventually { camera.snapshot.focus == .manual((start - 35) / 200) && dial.position == start - 35 }
}

@MainActor @Test func aFingerOrTheSystemOverlayStopsAFlick() async throws {
    let setup = try await Setup()
    let dial = setup.dial, camera = setup.camera
    dial.tap(.focus)
    for stop in [{ dial.stopGlide() }, { dial.isCoveredBySystem = true }] {
        let start = dial.position
        dial.beginDrag()
        dial.stopGlide()        // a second finger during a drag changes nothing
        dial.endDrag(velocity: 960)
        try await eventually { dial.position < start - 5 }
        stop()
        let rest = dial.position
        #expect(rest == rest.rounded() && rest > start - 35)
        try await eventually { camera.snapshot.focus == .manual(rest / 200) }
        #expect(dial.position == rest)
    }
}

@MainActor @Test func aModeWithoutMixesGetsBackToAuto() async throws {
    let setup = try await Setup(accepts: { $0.isFullyManual })
    let dial = setup.dial, camera = setup.camera
    camera.setBias(0.5)
    for _ in 0..<2 {
        dial.toggleAuto(.iso)
        try await eventually { camera.snapshot.exposure.isFullyManual }
        #expect(dial.note?.text == "This mode can’t mix auto and manual that way. The iris and the shutter are now manual.")
        dial.toggleAuto(.iso)
        try await eventually(3) { camera.snapshot.exposure == ExposureRequest(biasEV: 0.5) }
        #expect(dial.note?.text == "This mode can’t mix auto and manual that way. Iris, shutter and ISO are on auto.")
    }
}

@MainActor @Test func theDialStopsAtItsEnds() async throws {
    let setup = try await Setup()
    let dial = setup.dial, camera = setup.camera
    dial.tap(.iris)
    dial.beginDrag()
    dial.drag(by: -5000, isFine: false)
    #expect(dial.text(.iris) == "f/4")
    dial.endDrag(velocity: -3000)
    try await eventually { camera.snapshot.exposure.aperture == .manual(4) }
    dial.beginDrag()
    dial.drag(by: 5000, isFine: false)
    dial.endDrag(velocity: 0)
    #expect(dial.text(.iris) == "f/1.48")
    try await eventually { camera.snapshot.exposure.aperture == .manual(1.48) }
}

@MainActor @Test func atMostThirtyRequestsASecondAndAlwaysTheLast() async throws {
    let setup = try await Setup()
    let dial = setup.dial, camera = setup.camera
    dial.tap(.iso)
    dial.beginDrag()
    let start = ContinuousClock.now
    var goesUp = true
    while ContinuousClock.now - start < .milliseconds(1000) {
        setup.drag(entries: goesUp ? 1 : -1)
        goesUp.toggle()
        try await Task.sleep(for: .milliseconds(2))
    }
    let seconds = (ContinuousClock.now - start) / .seconds(1)
    #expect(setup.counter.requests.count > 5)
    #expect(Double(setup.counter.requests.count) <= seconds * 30 + 2)
    setup.drag(entries: 7)
    let wanted = dial.scale?.entries[Int(dial.position)].value
    dial.endDrag(velocity: 0)
    try await eventually { wanted != nil && camera.snapshot.exposure.iso.manualValue == wanted }
}

@MainActor @Test func aFixedIrisExplainsItself() async throws {
    let setup = try await Setup()
    let dial = setup.dial
    dial.tap(.iris)
    #expect(dial.owner == .iris)
    await setup.camera.select(.mm13)
    try await eventually { dial.owner == nil }
    dial.tap(.iris)
    #expect(dial.owner == nil)
    #expect(dial.note?.text == "The 13 mm lens has a fixed iris, f/2.2.")
    // The new lens is announced before its first values.
    try await eventually { dial.text(.iris) == "f/2.2" }
}

@MainActor @Test func theIrisGoesBackToAutoWhenAllThreeAreRefused() async throws {
    let setup = try await Setup(accepts: { !$0.isFullyManual })
    let dial = setup.dial, camera = setup.camera
    dial.toggleAuto(.iris)
    dial.toggleAuto(.shutter)
    try await eventually { camera.snapshot.exposure.aperture != .auto && camera.snapshot.exposure.shutterSeconds != .auto }
    dial.tap(.iso)
    dial.beginDrag()
    setup.drag(entries: 3)
    try await eventually { dial.note != nil }
    #expect(dial.note?.text == "This mode can’t lock all three. The iris is on auto.")
    #expect(dial.flashes == [.iris: 1])
    #expect(dial.isAuto(.iris) && !dial.isAuto(.iso))
}

@MainActor @Test func aRefusedValueJumpsBackEveryTime() async throws {
    let setup = try await Setup(accepts: { _ in false })
    let dial = setup.dial
    dial.tap(.iso)
    let start = dial.position
    // The second refusal looks like the first one in the snapshot.
    for _ in 0..<2 {
        dial.beginDrag()
        setup.drag(entries: 3)
        #expect(dial.position == start + 3)
        try await eventually(3) { dial.position == start }
        dial.endDrag(velocity: 0)
        #expect(dial.isAuto(.iso))
        #expect(dial.note?.text == "The camera can’t use these values together. Nothing changed.")
    }
}

@MainActor @Test func theShutterShowsAngleOrTime() async throws {
    let setup = try await Setup()
    let dial = setup.dial, camera = setup.camera
    #expect(dial.text(.shutter) == "180°")
    dial.switchShutterLabel()
    #expect(dial.text(.shutter) == "1/48")
    dial.tap(.shutter)
    let entry = try #require(dial.scale?.entries[Int(dial.position)])
    #expect(dial.label(of: entry) == "1/48")
    await camera.apply(.photo(.proRAW48))
    try await eventually { dial.text(.shutter) == "1/48" && camera.snapshot.mode == .photo(.proRAW48) }
    dial.switchShutterLabel()
    #expect(dial.text(.shutter).hasSuffix("°"))
}

@MainActor @Test func whiteBalanceHasStopsALockAndTint() async throws {
    let setup = try await Setup()
    let dial = setup.dial, camera = setup.camera
    dial.tap(.whiteBalance)
    dial.toggleWhiteBalanceLock()
    try await eventually { camera.snapshot.whiteBalance == .lockCurrent && dial.isWhiteBalanceLocked }
    #expect(!dial.isAuto(.whiteBalance))
    dial.setQuickKelvin(3200)
    #expect(dial.text(.whiteBalance) == "3200K")
    try await eventually { camera.snapshot.whiteBalance == .manual(kelvin: 3200, tint: 0) }
    dial.toggleTint()
    #expect(dial.axis == .tint)
    dial.beginDrag()
    setup.drag(entries: 6)
    dial.endDrag(velocity: 0)
    #expect(dial.tintText == "+6")
    try await eventually { camera.snapshot.whiteBalance == .manual(kelvin: 3200, tint: 6) }
    dial.setQuickKelvin(5600)
    try await eventually { camera.snapshot.whiteBalance == .manual(kelvin: 5600, tint: 6) }
    #expect(dial.axis == .kelvin)
}

@MainActor @Test func voiceOverMovesOneEntry() async throws {
    let setup = try await Setup()
    setup.dial.adjust(.iso, by: 1)
    #expect(setup.dial.text(.iso) == "ISO 125")
    let camera = setup.camera
    try await eventually { camera.snapshot.exposure.iso == .manual(125) }
}
