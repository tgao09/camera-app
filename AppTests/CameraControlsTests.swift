import CamCore
import Foundation
import Synchronization
import Testing
@testable import ProCam

private let log2 = CaptureMode.video(FormatChoice.standardMode(.log2))
private let raw = CaptureMode.video(FormatChoice.standardMode(.rawOpenGate))

private func makeCapabilities(irises: ClosedRange<Double> = 1.48...4, focus: Bool = true) -> LensCapabilities {
    LensCapabilities(lens: .wide24, apertureStops: irises.lowerBound == irises.upperBound ? [irises.lowerBound] : [1.48, 2, 4],
                     apertureRange: irises, isoRange: 50...6400, shutterRange: 1.0 / 8000...1.0 / 24,
                     maxZoomBeforeUpscale: 2, supportsManualFocus: focus, videoModes: [], photoModes: [])
}

private func makePlan(_ mode: CaptureMode = log2, _ capabilities: LensCapabilities = makeCapabilities(),
                      lenses: Set<Lens> = Set(Lens.allCases), looks: [CameraButtonLooks.Item] = []) -> CameraButtonPlan {
    CameraButtonPlan(lenses: lenses, mode: mode, capabilities: capabilities, looks: looks)
}

private func makeSnapshot(_ change: (inout CameraSnapshot) -> Void = { _ in }) -> CameraSnapshot {
    var snapshot = CameraSnapshot()
    snapshot.phase = .running
    snapshot.mode = log2
    snapshot.layout = .singleStream
    snapshot.capabilities = makeCapabilities()
    snapshot.readout = CameraReadout(aperture: 2, shutterSeconds: 1.0 / 48, iso: 405, lensPosition: 0.7,
                                     kelvin: 5600, tint: 0, meterOffsetEV: 0, isFocusing: false)
    change(&snapshot)
    return snapshot
}

// MARK: The controls

@Test func theControlsComeInTheOrderOfTheSpec() throws {
    let controls = makePlan(looks: [.init(id: "a", name: "Night")]).controls
    #expect(controls.map(\.kind) == [.lens, .iris, .shutter, .iso, .focus, .look])
    #expect(controls[0].labels == ["13 mm", "24 mm", "48 mm", "100 mm", "200 mm"])
    #expect(controls[2].labels.contains("180°"))
    #expect(controls[4].labels.isEmpty)
    #expect(controls[5].labels == ["None", "Night"])
}

@Test func onlyLensesThatWorkInTheModeAreOffered() {
    #expect(makePlan(raw).stops == [.mm13, .mm24, .mm100])
    #expect(makePlan(lenses: [.wide24]).stops == [.mm24, .mm48])
}

@Test func everyLabelLeadsToItsValue() throws {
    let plan = makePlan(looks: [.init(id: "a", name: "Night")])
    let iso = try #require(plan.controls.first { $0.kind == .iso }?.labels.firstIndex(of: "400"))
    #expect(plan.action(.iso, at: Double(iso)) == .iso(400))
    #expect(plan.position(.iso, in: makeSnapshot(), activeLook: nil) == Double(iso))
    #expect(plan.position(.iso, in: makeSnapshot { $0.exposure.iso = .manual(50) }, activeLook: nil) == 0)
    #expect(plan.action(.lens, at: 3) == .lens(.mm100))
    #expect(plan.action(.look, at: 0) == .look(id: nil))
    #expect(plan.action(.look, at: 1) == .look(id: "a"))
    #expect(plan.action(.look, at: 2) == nil)
    #expect(plan.action(.iris, at: 99) == nil)
    #expect(plan.position(.look, in: makeSnapshot(), activeLook: "a") == 1)
    #expect(plan.position(.look, in: makeSnapshot(), activeLook: "gone") == nil)
    #expect(plan.position(.focus, in: makeSnapshot(), activeLook: nil) == 0.7)
}

@Test func whatCantMoveIsOff() {
    #expect(makePlan().canMove(.iris, in: makeSnapshot()))
    #expect(!makePlan(log2, makeCapabilities(irises: 2...2)).canMove(.iris, in: makeSnapshot()))
    #expect(!makePlan(log2, makeCapabilities(focus: false)).canMove(.focus, in: makeSnapshot()))
    #expect(!makePlan().canMove(.look, in: makeSnapshot()))
    let withLook = makePlan(looks: [.init(id: "a", name: "Night")])
    #expect(withLook.canMove(.look, in: makeSnapshot()))
    #expect(!withLook.canMove(.look, in: makeSnapshot { $0.layout = .movieFile }))
    // During a take only the crop of the same lens is left.
    let recording = RecorderStatus.recording(seconds: 1, dropped: 0)
    #expect(makePlan().canMove(.lens, in: makeSnapshot { $0.recording = recording }))
    #expect(!makePlan().canMove(.lens, in: makeSnapshot { $0.recording = recording; $0.stop = .mm13 }))
}

// MARK: From the button to the camera

private actor FakeButton: CameraButtonHosting {
    nonisolated let press: AsyncStream<CameraButtonAction>.Continuation
    private let actions: AsyncStream<CameraButtonAction>
    nonisolated let looks = Mutex(CameraButtonLooks())
    init() { (actions, press) = AsyncStream.makeStream(of: CameraButtonAction.self) }
    func buttonActions() -> AsyncStream<CameraButtonAction> { actions }
    func show(looks new: CameraButtonLooks) { looks.withLock { $0 = new } }
}

@MainActor @Test func theButtonDrivesTheSameModelsAsTheScreen() async throws {
    let model = AppModel(environment: .fake()), host = FakeButton()
    let button = CameraButtonModel(host: host, camera: model.camera, dial: model.dial, looks: model.looks,
                                   screen: model.screen, takes: model.takes, calibration: model.calibration, bench: model.bench,
                                   banner: model.banner)
    try await eventually { model.camera.snapshot.readout != nil && model.camera.snapshot.capabilities != nil }

    host.press.yield(.covers(true))
    host.press.yield(.iso(400))
    host.press.yield(.focus(0.25))
    try await eventually {
        model.dial.isCoveredBySystem && model.camera.snapshot.exposure.iso == .manual(400)
            && model.camera.snapshot.focus == .manual(0.25)
    }
    #expect(model.dial.text(.iso) == "ISO 400")

    // Only the lens it stops on counts.
    host.press.yield(.lens(.mm48))
    host.press.yield(.lens(.mm100))
    try await eventually { model.camera.snapshot.stop == .mm100 }

    if let look = model.looks.looks.first {
        host.press.yield(.look(id: look.id))
        try await eventually { model.looks.active?.id == look.id && host.looks.withLock { $0.activeID } == look.id }
        host.press.yield(.look(id: nil))
        try await eventually { model.looks.active == nil && host.looks.withLock { $0.activeID } == nil }
    }
    host.press.yield(.covers(false))
    try await eventually { !model.dial.isCoveredBySystem }
    withExtendedLifetime(button) {}
}
