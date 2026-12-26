import CamCore
import SwiftUI
import Testing
@testable import ProCam

@MainActor private func makeModel(preview: FakePreview) -> AppModel {
    var environment = AppEnvironment.fake()
    environment.preview = preview
    return AppModel(environment: environment)
}

@MainActor @Test func framesReachThePreviewWhileTheAppIsActive() async throws {
    let preview = FakePreview()
    let model = makeModel(preview: preview)
    model.sceneChanged(to: .active)
    try await eventually { preview.stats().drawn >= 3 && model.camera.snapshot.phase == .running }
    model.sceneChanged(to: .background)
    try await eventually { model.camera.snapshot.phase == .idle }
}

@MainActor @Test func previewSettingsFollowEveryModel() async throws {
    let preview = FakePreview()
    let model = makeModel(preview: preview)
    #expect(preview.settings.calibration == .builtIn(.wide24))

    let look = Look(id: "cube.test", name: "Test", kind: .cube(file: "test.cube", input: .appleLog2))
    model.looks.videoLook = look
    try await eventually { preview.settings.look == look }
    // A second change proves that the model keeps following.
    model.scopes.showsZebras = false
    try await eventually { !preview.settings.showsZebras }

    await model.camera.select(.mm100)
    try await eventually { preview.settings.calibration?.lens == .tele100 }
    await model.camera.apply(.photo(.proRAW48))
    try await eventually { preview.settings.look == nil }
}

@MainActor @Test func quickChangesToTwoControlsBothStay() async throws {
    let model = makeModel(preview: FakePreview())
    try await eventually { model.camera.snapshot.readout != nil }
    model.camera.setISO(.manual(400))
    model.camera.setIris(.manual(2.8))
    try await eventually { model.camera.snapshot.readout?.iso == 400 && model.camera.snapshot.readout?.aperture == 2.8 }
}

@MainActor @Test func aRefusedLensShowsABanner() async throws {
    let model = makeModel(preview: FakePreview())
    await model.camera.apply(.video(VideoMode(source: .log2OpenGate, width: 1920, height: 1440, rate: .fps24,
                                              codec: .proRes422HQ)))
    await model.camera.select(.mm48)
    #expect(model.banner.message?.text == "48 mm isn't available in open gate.")
}
