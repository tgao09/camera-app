import CamCore
import Foundation
import SwiftUI
import Testing
@testable import ProCam

private func cubeText(_ title: String, level: Double = 1) throws -> Data {
    Data(try CubeFile(title: title, size: 2) { ($0 * level, $1, $2) }.text().utf8)
}

private func write(_ data: Data, to folder: URL, _ name: String) throws -> URL {
    let url = folder.appending(path: name)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
    return url
}

private func copies(_ folders: AppFolders) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folders.importedLUTs().path).filter { $0.hasSuffix(".cube") }
}

@Test func aLUTIsCopiedNamedAndRemembered() async throws {
    let folders = AppFolders.temporary()
    let library = LUTLibrary(folders: folders)
    let source = try write(cubeText("Warm"), to: folders.documents, "AppleLog_Warm.cube")
    guard case .new(let candidate) = try await library.read(source) else { return #expect(Bool(false), "already known") }
    #expect(candidate.name == "AppleLog_Warm" && candidate.guess == .appleLog)
    let record = try await library.add(candidate, input: .appleLog)
    #expect(record.id.count == "cube.".count + 12)
    #expect(try copies(folders) == [record.file])

    guard case .known(let again) = try await library.read(source) else { return #expect(Bool(false), "not known") }
    #expect(again.id == record.id)
    try await library.rename(record.id, to: "  Warm evening ")
    try await library.rename(record.id, to: "   ")
    try await library.setInput(record.id, to: .rec709)
    let later = LUTLibrary(folders: folders).recordsAtLaunch
    #expect(later.map(\.name) == ["Warm evening"] && later.map(\.input) == [.rec709])
    try await library.delete(record.id)
    #expect(try copies(folders).isEmpty)
    #expect(LUTLibrary(folders: folders).recordsAtLaunch.isEmpty)
    #expect(FileManager.default.fileExists(atPath: source.path))
}

@Test func aBadFileSaysWhy() async throws {
    let folders = AppFolders.temporary()
    let url = try write(Data("LUT_1D_SIZE 2\n0 0 0\n1 1 1\n".utf8), to: folders.documents, "Curve.cube")
    do {
        _ = try await LUTLibrary(folders: folders).read(url)
        Issue.record("accepted")
    } catch {
        #expect(error.localizedDescription.contains("Curve") && error.localizedDescription.contains("1D LUT"))
    }
    #expect(try copies(folders).isEmpty)
}

@Test func droppedFilesAreOfferedOnce() async throws {
    let folders = AppFolders.temporary(), library = LUTLibrary(folders: folders)
    let dropped = try folders.droppedLUTs()
    _ = try write(cubeText("A"), to: dropped, "a.cube")
    _ = try write(cubeText("A"), to: dropped, "copy of a.CUBE")
    _ = try write(cubeText("B", level: 0.5), to: dropped, "pack/b.cube")
    let broken = try write(Data("LUT_3D_SIZE 2\n0 0 0\n".utf8), to: dropped, "c.cube")
    _ = try write(Data("hello".utf8), to: dropped, "readme.txt")

    let first = try await library.scanDropped()
    #expect(first.candidates.map(\.name) == ["a", "b"])
    #expect(first.errors.map(\.name) == ["c"])
    // Unanswered questions come back, everything else is settled.
    let second = try await library.scanDropped()
    #expect(second.candidates.count == 2 && second.errors.isEmpty)
    _ = try await library.add(first.candidates[0], input: .appleLog2)
    try await library.decline(first.candidates[1])
    #expect(try copies(folders).count == 1)
    #expect(try await library.scanDropped().candidates.isEmpty)
    #expect(try await LUTLibrary(folders: folders).scanDropped().candidates.isEmpty)
    // The rest of a file that was still being copied.
    try cubeText("C", level: 0.2).write(to: broken)
    #expect(try await library.scanDropped().candidates.map(\.name) == ["c"])
}

@Test func leftOverCopiesAreRemoved() async throws {
    let folders = AppFolders.temporary()
    _ = try await LUTLibrary(folders: folders).read(write(cubeText("A"), to: folders.documents, "a.cube"))
    #expect(try copies(folders).count == 1)
    _ = try await LUTLibrary(folders: folders).scanDropped()
    #expect(try copies(folders).isEmpty)
}

@Test func aDamagedListIsMadeAgainFromTheCopies() async throws {
    let folders = AppFolders.temporary()
    let source = try write(cubeText("Apple Log warm"), to: folders.documents, "a.cube")
    let library = LUTLibrary(folders: folders)
    guard case .new(let candidate) = try await library.read(source) else { return #expect(Bool(false), "already known") }
    let record = try await library.add(candidate, input: .rec709)
    _ = try write(Data("no list".utf8), to: folders.importedLUTs(), "library.json")

    #expect(LUTLibrary(folders: folders).wasReset)
    let later = LUTLibrary(folders: folders)
    #expect(!later.wasReset)
    _ = try await later.scanDropped()
    #expect(try copies(folders) == [record.file])
    #expect(later.recordsAtLaunch.map(\.name) == ["Apple Log warm"])
    #expect(later.recordsAtLaunch.map(\.input) == [.appleLog] && later.recordsAtLaunch.first?.id == record.id)
}

@Test func aFileThatCouldNotBeCopiedIsOfferedAgain() async throws {
    let folders = AppFolders.temporary(), library = LUTLibrary(folders: folders)
    _ = try await library.scanDropped()     // the first scan also tidies up, and would clear the way
    _ = try write(cubeText("A"), to: folders.droppedLUTs(), "a.cube")
    // A folder in the way of the copy stands in for a full phone.
    guard case .new(let candidate) = try await library.read(folders.droppedLUTs().appending(path: "a.cube")) else {
        return #expect(Bool(false), "already known")
    }
    try await library.decline(candidate)
    let place = try folders.importedLUTs().appending(path: "\(candidate.sha256).cube")
    _ = try write(Data(), to: place, "inside")
    #expect(try await library.scanDropped().errors.map(\.isFinal) == [false])
    try FileManager.default.removeItem(at: place)
    #expect(try await library.scanDropped().candidates.count == 1)
}

@MainActor @Test func questionsComeOneAfterTheOther() async throws {
    let folders = AppFolders.temporary()
    let looks = AppModel(environment: .fake(folders: folders)).looks
    let files = [try write(cubeText("A"), to: folders.documents, "a.cube"),
                 try write(cubeText("B", level: 0.5), to: folders.documents, "b.cube")]
    await looks.importFiles(files + files)
    let first = try #require(looks.question)
    #expect(first.name == "a")
    await looks.answer(first, input: nil)
    let second = try #require(looks.question)
    #expect(second.name == "b")
    await looks.answer(second, input: .appleLog2)
    #expect(looks.question == nil && looks.luts.map(\.name) == ["b"])
}

@MainActor @Test func theLookOfEachModeSurvivesARelaunch() async throws {
    let folders = AppFolders.temporary()
    let model = AppModel(environment: .fake(folders: folders))
    #expect(model.looks.looks.contains { $0.id == "cube.neutral709" })
    model.sceneChanged(to: .active)
    try await eventually { model.camera.snapshot.phase == .running }

    let source = try write(cubeText("Mine"), to: folders.documents, "Mine.cube")
    await model.looks.importFiles([source])
    let asked = try #require(model.looks.question)
    #expect(asked.guess == .appleLog2 && model.looks.luts.isEmpty)
    await model.looks.answer(asked, input: .rec709)
    #expect(model.looks.question == nil)
    let mine = try #require(model.looks.videoLook)
    #expect(mine.name == "Mine" && model.looks.photoLook == nil)

    model.screen.show(photo: true)
    try await eventually { model.screen.isPhoto }
    model.looks.apply(model.looks.looks.first)
    #expect(model.looks.active?.id == "cube.neutral709" && model.looks.videoLook == mine)
    model.sceneChanged(to: .background)

    await model.settings.store.flush()
    let later = AppModel(environment: .fake(folders: folders)).looks
    #expect(later.videoLook == mine && later.photoLook?.id == "cube.neutral709")

    // Changes reach the active look, and deleting it brings the normal view back.
    let record = try #require(later.luts.first)
    await later.setInput(record, to: .appleLog)
    #expect(later.videoLook?.kind == .cube(file: record.file, input: .appleLog))
    await later.delete(record)
    #expect(later.videoLook == nil && later.luts.isEmpty)
}

@MainActor @Test func aLUTFromTheComputerDoesNotReplaceTheLook() async throws {
    let folders = AppFolders.temporary()
    let model = AppModel(environment: .fake(folders: folders))
    _ = try write(cubeText("Dropped"), to: folders.droppedLUTs(), "Dropped.cube")
    await model.looks.findDroppedFiles()
    let asked = try #require(model.looks.question)
    await model.looks.answer(asked, input: .appleLog2)
    #expect(model.looks.luts.map(\.name) == ["Dropped"] && model.looks.active == nil)
    // It waits in the fridge, and the banner says so.
    #expect(model.looks.bar.isEmpty && model.looks.rest.contains { $0.name == "Dropped" })
    #expect(model.banner.message?.text.contains("Film Fridge") == true)
}

@MainActor @Test func theBarHasOnlyTheAddedLooks() async throws {
    let folders = AppFolders.temporary()
    let model = AppModel(environment: .fake(folders: folders)), looks = model.looks
    let plain = try #require(looks.current("cube.neutral709"))
    #expect(looks.bar.isEmpty && looks.rest == looks.looks)

    // One that is only tried stands in the bar for as long as it is on.
    looks.apply(plain)
    #expect(looks.bar.isEmpty && looks.looks(with: looks.active) == [plain])
    looks.apply(nil)
    #expect(looks.looks(with: looks.active).isEmpty)

    await looks.importFiles([try write(cubeText("Mine"), to: folders.documents, "Mine.cube")])
    await looks.answer(try #require(looks.question), input: .appleLog2)
    let mine = try #require(looks.active)
    looks.addToBar(plain)
    #expect(looks.bar.map(\.id) == [mine.id, plain.id])
    looks.moveInBar(from: [1], to: 0)
    #expect(looks.bar.map(\.id) == [plain.id, mine.id])
    #expect(!looks.rest.contains { looks.isInBar($0) })

    await model.settings.store.flush()
    let later = AppModel(environment: .fake(folders: folders)).looks
    #expect(later.bar.map(\.id) == [plain.id, mine.id])
    // Out of the bar doesn't mean gone, or switched off.
    later.removeFromBar(mine)
    #expect(later.bar.map(\.id) == [plain.id] && later.active == mine && later.rest.contains(mine))
    later.addToBar(mine)
    await later.delete(mine)
    #expect(later.bar.map(\.id) == [plain.id] && later.current(mine.id) == nil)
}

@MainActor @Test func theFirstLaunchKeepsTheLooksInUse() async throws {
    let folders = AppFolders.temporary()
    let store = SettingsStore(folders: folders)
    store.update {
        $0.videoLookID = "cube.neutral709"
        $0.photoLookID = "film.day250.print83"
        $0.lookChanges = ["film.mono400": ["grain": 0.5]]
    }
    await store.flush()
    let model = AppModel(environment: .fake(folders: folders))
    // The film looks follow when the engine has answered, and their places are kept until then.
    #expect(model.settings.lookBar?.ids == ["cube.neutral709", "film.day250.print83", "film.mono400"])
    try await eventually(60) { model.looks.bar.count == 3 }
    #expect(model.looks.bar.map(\.id) == model.settings.lookBar?.ids)
}

@MainActor @Test func aSavedLookStandsBesideItsOrigin() async throws {
    let looks = AppModel(environment: .fake()).looks
    let plain = try #require(looks.current("cube.neutral709"))
    try await eventually(60) { looks.current("film.mono400") != nil }
    looks.addToBar(plain)
    looks.addToBar(try #require(looks.current("film.mono400")))
    looks.apply(plain)
    looks.move(.grain, to: 1)
    await looks.saveAsNew(plain, name: "Grainy")
    #expect(looks.bar.map(\.name) == ["Effects only", "Grainy", "Mono 400"])
}

/// Part of `screenshotsOfTheMainScreen`, because two tests can't turn the same screen at the same time.
@MainActor func takeScreenshotsOfTheLooks() async throws {
    let folders = AppFolders.temporary()
    let model = AppModel(environment: .fake(folders: folders))
    model.sceneChanged(to: .active)
    try await eventually { model.camera.snapshot.phase == .running }
    for name in ["Golden hour", "A LUT with a name that is far too long"] {
        await model.looks.importFiles([try write(cubeText(name, level: 0.6), to: folders.documents, "\(name).cube")])
        if let asked = model.looks.question { await model.looks.answer(asked, input: .appleLog2) }
    }
    model.looks.apply(model.looks.looks.first)
    model.screen.panel = .looks
    try await screenshot(model, "looks")
    try await Task.sleep(for: .milliseconds(300))
    try await eventually(60) { model.looks.current("film.mono400") != nil }
    for id in ["film.gold200.print83", "film.mono400"] { model.looks.addToBar(try #require(model.looks.current(id))) }
    await model.looks.swatches.load(model.looks.looks)
    #expect(model.looks.looks.allSatisfy { model.looks.swatches.image(of: $0) != nil })
    try await screenshot(model, "fridge", other: AnyView(NavigationStack {
        CameraFridge(model: model).navigationTitle(LookFridge.title).navigationBarTitleDisplayMode(.inline)
    }.preferredColorScheme(.dark)))
    try await Task.sleep(for: .milliseconds(300))   // closing the last window also ends the editing, a moment later
    model.looks.move(.strength, to: 0.7)
    model.looks.move(.grain, to: 1)
    model.looks.endMove()
    let changed = try #require(model.looks.active)
    await model.looks.saveAsNew(changed, name: "Late summer")
    model.looks.move(.halation, to: 0.8)
    model.looks.endMove()
    // The strip with a saved look and its dot, then the sliders.
    try await screenshot(model, "looks-changed")
    try await Task.sleep(for: .milliseconds(300))
    model.screen.panel = .lookEditor
    try await screenshot(model, "looks-edit")
    #expect(model.looks.active.map(model.looks.isChanged) == true)
    model.sceneChanged(to: .background)
}
