import CamCore
import Foundation
import Testing
@testable import ProCam

private let neutral = "cube.neutral709"

private func files(_ folders: AppFolders) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folders.savedLooks().path).sorted()
}

/// An imported LUT, active for video.
@MainActor private func importLUT(_ name: String, into model: AppModel) async throws -> LUTRecord {
    let folder = model.environment.folders.documents, file = folder.appending(path: "\(name).cube")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(CubeFile(title: name, size: 2) { ($0 * 0.7, $1, $2) }.text().utf8).write(to: file)
    await model.looks.importFiles([file])
    await model.looks.answer(try #require(model.looks.question), input: .appleLog2)
    return try #require(model.looks.luts.first { $0.name == name })
}

/// Another model on the same folders, as after a launch.
@MainActor private func relaunch(_ model: AppModel) async -> AppModel {
    await model.settings.store.flush()
    return AppModel(environment: .fake(folders: model.environment.folders))
}

@MainActor @Test func movedSlidersShowAtOnceAndCanBeReset() async throws {
    let model = AppModel(environment: .fake()), looks = model.looks
    let plain = try #require(looks.looks.first { $0.id == neutral })
    looks.apply(plain)
    #expect(!looks.isChanged(plain) && looks.value(of: .strength) == 1)

    looks.move(.grain, to: 0.504)
    #expect(looks.active?.effects == LookEffects(grain: 0.5))
    #expect(model.previewSettings.look == looks.active)
    looks.move(.mist, to: 7)
    looks.endMove()
    #expect(looks.active?.effects == LookEffects(grain: 0.5, mist: 1))
    #expect(looks.isChanged(plain))
    looks.move(.pushPull, to: 1)        // a LUT can't be pushed
    #expect(looks.value(of: .pushPull) == 0)

    looks.reset(.mist)
    #expect(looks.active?.effects == LookEffects(grain: 0.5))
    // Moved back by hand counts as unchanged, too.
    looks.move(.grain, to: 0)
    looks.endMove()
    #expect(!looks.isChanged(plain) && looks.active == plain)
    looks.move(.vignette, to: 1)
    looks.resetAll()
    #expect(!looks.isChanged(plain) && looks.active == plain)
}

@MainActor @Test func movedSlidersStayWithTheirLook() async throws {
    let model = AppModel(environment: .fake()), looks = model.looks
    let plain = try #require(looks.looks.first { $0.id == neutral })
    looks.apply(plain)
    looks.move(.halation, to: 1.2)
    looks.endMove()
    looks.apply(nil)
    #expect(looks.active == nil)

    let later = await relaunch(model).looks
    #expect(later.isChanged(plain) && later.active == nil)
    later.apply(plain)
    #expect(later.active?.effects == LookEffects(halation: 1.2))
}

@MainActor @Test func aSavedLookIsThereAfterARelaunch() async throws {
    let model = AppModel(environment: .fake()), looks = model.looks
    let plain = try #require(looks.looks.first { $0.id == neutral })
    looks.apply(plain)
    looks.move(.strength, to: 0.6)
    looks.move(.exposure, to: -0.5)
    await looks.saveAsNew(plain, name: "  Evening: warm ")

    let mine = try #require(looks.active)
    #expect(mine.id == "mine.evening-warm" && mine.name == "Evening: warm")
    #expect(mine.strength == 0.6 && mine.effects == LookEffects(exposureEV: -0.5))
    #expect(looks.isSaved(mine) && looks.isOwn(mine))
    // The look it came from is as it was.
    #expect(looks.looks.contains(plain))
    #expect(!looks.isChanged(plain) && !looks.isChanged(mine) && !looks.isOwn(plain))
    #expect(try files(model.environment.folders) == ["mine.evening-warm.json"])
    // The same name again must not replace the first one.
    await looks.saveAsNew(mine, name: "Evening: warm")
    #expect(looks.saved.map(\.id).sorted() == ["mine.evening-warm", "mine.evening-warm-2"])

    let later = await relaunch(model).looks
    #expect(later.saved == looks.saved)
    #expect(later.videoLook == looks.active && later.videoLook != nil)
}

@MainActor @Test func savedLooksCanBeChangedRenamedAndDeleted() async throws {
    let model = AppModel(environment: .fake()), looks = model.looks
    let plain = try #require(looks.looks.first { $0.id == neutral })
    looks.apply(plain)
    await looks.saveAsNew(plain, name: "")
    let mine = try #require(looks.active)
    #expect(mine.name == "\(plain.name) copy")

    looks.move(.grain, to: 1)
    #expect(looks.isChanged(mine) && looks.usualValue(of: .grain) == 0)
    await looks.saveChanges(of: mine)
    #expect(!looks.isChanged(mine) && looks.usualValue(of: .grain) == 1)
    await looks.rename(mine, to: "Dusk")
    await looks.rename(mine, to: "  ")
    let renamed = try #require(looks.active)
    #expect(renamed.id == mine.id && renamed.name == "Dusk" && renamed.effects == LookEffects(grain: 1))
    #expect(await relaunch(model).looks.videoLook == renamed)

    // Nothing happens to a look of the app.
    await looks.rename(plain, to: "Other")
    await looks.delete(plain)
    #expect(looks.looks.contains(plain))
    await looks.delete(renamed)
    #expect(looks.active == nil && looks.saved.isEmpty)
    #expect(try files(model.environment.folders).isEmpty)
    #expect(await relaunch(model).looks.active == nil)
}

@MainActor @Test func savedLooksFollowTheirLUT() async throws {
    let model = AppModel(environment: .fake()), looks = model.looks
    let lut = try await importLUT("Golden", into: model)
    await looks.saveAsNew(lut.look, name: "Mine")
    #expect(looks.active?.id == "mine.mine")
    await looks.setInput(lut, to: .appleLog)
    #expect(looks.active?.kind == .cube(file: lut.file, input: .appleLog))

    await looks.delete(lut)
    #expect(looks.luts.count == 1 && model.banner.message?.text.contains("Mine") == true)
    await looks.delete(try #require(looks.active))
    await looks.delete(lut)
    #expect(looks.luts.isEmpty && looks.active == nil)
}

@MainActor @Test func aDamagedLookIsReportedAndKept() async throws {
    let folders = AppFolders.temporary()
    try Data("{}".utf8).write(to: folders.savedLooks().appending(path: "mine.broken.json"))
    let model = AppModel(environment: .fake(folders: folders))
    #expect(model.looks.saved.isEmpty && model.looks.looks.contains { $0.id == neutral })
    #expect(model.banner.message?.text.contains("saved look") == true)
    // A new look with that name doesn't replace the file.
    let plain = try #require(model.looks.looks.first { $0.id == neutral })
    model.looks.apply(plain)
    await model.looks.saveAsNew(plain, name: "Broken")
    #expect(model.looks.active?.id == "mine.broken-2")
    #expect(try files(folders) == ["mine.broken-2.json", "mine.broken.json"])
    #expect(try Data(contentsOf: folders.savedLooks().appending(path: "mine.broken.json")) == Data("{}".utf8))
}

@MainActor @Test func holdingThePictureShowsTheNormalView() throws {
    let model = AppModel(environment: .fake())
    model.looks.apply(model.looks.looks.first)
    #expect(model.previewSettings.look != nil)
    model.looks.isComparing = true
    #expect(model.previewSettings.look == nil && model.looks.active != nil)
    model.looks.isComparing = false
    #expect(model.previewSettings.look == model.looks.active)
}

#if canImport(FilmEngineC)
/// Without the engine the film looks are LUTs, which have no push and pull.
@MainActor private func looksWithFilm(pace: Duration) async throws -> LooksModel {
    let model = AppModel(environment: .fake()), folders = model.environment.folders
    let looks = LooksModel(library: LUTLibrary(folders: folders), store: SavedLooks(folders: folders),
                           files: LUTFiles(folders: folders), settings: model.settings, camera: model.camera,
                           banner: model.banner, pace: pace)
    try await eventually(60) { looks.looks.contains { $0.id == "film.day250.print83" } }
    looks.apply(looks.looks.first { $0.id == "film.day250.print83" })
    return looks
}

@MainActor @Test func pushAndPullIsPaced() async throws {
    let slow = try await looksWithFilm(pace: .seconds(60))
    let usual = try #require(slow.active?.film)
    slow.move(.pushPull, to: 0.5)
    slow.move(.pushPull, to: 1)
    // The slider follows the finger, the picture waits for the pause to end.
    #expect(slow.value(of: .pushPull) == 1 && slow.active?.film?.pushPullStops == 0.5)
    slow.endMove()
    #expect(slow.active?.film?.pushPullStops == 1)
    slow.move(.printLight, to: 1)
    slow.move(.printLight, to: 2)
    #expect(slow.active?.film?.printEV == 2)
    slow.resetAll()
    #expect(slow.active?.film == usual)

    let quick = try await looksWithFilm(pace: .milliseconds(20))
    quick.move(.pushPull, to: 0.5)
    quick.move(.pushPull, to: 1)
    try await eventually { quick.active?.film?.pushPullStops == 1 }
}

@MainActor @Test func aSavedFilmLookHasItsLUT() async throws {
    let looks = try await looksWithFilm(pace: .milliseconds(20))
    let old = try #require(looks.active)
    looks.move(.halation, to: 2)
    await looks.saveAsNew(old, name: "Night")
    let mine = try #require(looks.active)
    #expect(mine.id == "mine.night" && mine.film?.halation == 2)
    let baked = try #require(FilmEngine.bakedLUT(for: mine))
    #expect(baked.id == mine.id && baked.effects?.halation == 2)
    #expect(baked.kind == FilmEngine.bakedLUT(for: old)?.kind)
}
#endif
