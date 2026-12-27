import CamCore
import SwiftUI
import Testing
@testable import ProCam

@MainActor private func runningModel(_ folders: AppFolders = .temporary()) async throws -> AppModel {
    let model = AppModel(environment: .fake(folders: folders))
    model.sceneChanged(to: .active)
    try await eventually { model.camera.snapshot.phase == .running }
    return model
}

@MainActor @Test func theModeSheetAppliesWhatWasPicked() async throws {
    let model = try await runningModel()
    defer { model.sceneChanged(to: .background) }
    let raw = FormatChoice.standardMode(.rawOpenGate)
    model.screen.sheet = .modes
    model.choose(raw)
    #expect(model.screen.sheet == nil)
    try await eventually { model.camera.snapshot.mode == .video(raw) }

    // Not during a take, however the sheet got there.
    model.takes.status = .recording(seconds: 1, dropped: 0)
    model.choose(FormatChoice.standardMode(.log2))
    #expect(model.banner.message?.text == "The mode can't change during a take.")
    #expect(model.camera.snapshot.mode == .video(raw))
}

@MainActor @Test func theGuidesSurviveARelaunch() async throws {
    let folders = AppFolders.temporary()
    let first = AppModel(environment: .fake(folders: folders))
    #expect(first.settings.framingGuides.isEmpty)
    first.settings.framingGuides.toggle(.r239)
    first.settings.framingGuides.toggle(.r4x5)
    await first.environment.settings.flush()
    let second = AppModel(environment: .fake(folders: folders))
    #expect(second.settings.framingGuides == [.r239, .r4x5])
    #expect(second.settings.framingGuides.main == .r239)
}

@MainActor @Test func stabilizationIsForAppleLogAndStaysChosen() async throws {
    let model = try await runningModel()
    defer { model.sceneChanged(to: .background) }
    #expect(model.settings.steadiness == .off && !model.camera.snapshot.isSteadied)
    #expect(SteadinessRow.note(for: model.camera.snapshot) == nil)
    await model.camera.set(steadiness: .strong)
    try await eventually { model.camera.snapshot.isSteadied && SteadinessRow.note(for: model.camera.snapshot) != nil }
    await model.camera.apply(.video(FormatChoice.standardMode(.rawOpenGate)))
    try await eventually { !model.camera.snapshot.isSteadied && model.camera.snapshot.steadiness == .strong }
    await model.camera.apply(.video(FormatChoice.standardMode(.log2)))
    try await eventually { model.camera.snapshot.isSteadied }
}

@MainActor @Test func theAnamorphicLensStretchesOnlyVideo() async throws {
    let folders = AppFolders.temporary()
    let first = try await runningModel(folders)
    #expect(first.desqueeze == 1 && first.previewSettings.desqueeze == 1)
    first.scopes.desqueeze = 1.33
    #expect(first.previewSettings.desqueeze == 1.33)
    await first.camera.apply(.photo(.proRAW48))
    try await eventually { first.isPhotoMode }
    #expect(first.previewSettings.desqueeze == 1)
    first.sceneChanged(to: .background)
    await first.environment.settings.flush()
    let second = AppModel(environment: .fake(folders: folders))
    #expect(second.previewSettings.desqueeze == 1.33)
    // A broken settings file must not break the screen.
    second.settings.desqueeze = 0
    #expect(second.previewSettings.desqueeze == 1)
}

/// Called by `screenshotsOfTheMainScreen`, so that only one window is on screen at a time.
@MainActor func takeScreenshotsOfTheGuides() async throws {
    let model = try await runningModel()
    defer { model.sceneChanged(to: .background) }
    for shape in ["16x9", "4x3"] {
        if shape == "4x3" {
            model.choose(FormatChoice.standardMode(.log2OpenGate))
            try await eventually { model.camera.snapshot.mode?.video?.source == .log2OpenGate }
            // The fake camera always sends 16:9. Squeezed by a quarter, the picture gets the shape of open gate.
            model.scopes.desqueeze = 0.75
        }
        for guide in FramingGuide.choices {
            model.settings.framingGuides = [guide]
            try await screenshot(model, "guide-\(guide.rawValue)-on-\(shape)")
        }
        model.settings.framingGuides = [.r239, .r9x16]
        try await screenshot(model, "guides-two-on-\(shape)")
    }
    model.scopes.desqueeze = 1.33
    try await screenshot(model, "guides-two-on-anamorphic")
    await model.camera.set(steadiness: .strong)
    model.screen.isDrawerOpen = true
    try await screenshot(model, "guides-drawer")
    model.screen.isDrawerOpen = false
    model.screen.sheet = .modes
    try await screenshot(model, "modes")
}
