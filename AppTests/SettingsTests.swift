import CamCore
import Foundation
import Testing
@testable import ProCam

@Test func foldersAreMadeAndNamedByDay() throws {
    let folders = AppFolders.temporary()
    let utc = try #require(TimeZone(identifier: "UTC"))
    let date = Date(timeIntervalSince1970: 1_798_299_000)      // 26 December 2026, 15:30 UTC
    #expect(AppFolders.day(date, in: utc) == "2026-12-26")
    #expect(AppFolders.minute(date, in: utc) == "2026-12-26-1530")
    let takes = try folders.takes(on: date)
    #expect(takes.path.hasSuffix("Documents/Takes/\(AppFolders.day(date))"))
    #expect(FileManager.default.fileExists(atPath: takes.path))
    try FileManager.default.removeItem(at: folders.documents)
    try folders.createVisible()
    #expect(try FileManager.default.contentsOfDirectory(atPath: folders.documents.path).sorted()
        == ["LUTs", "Photos", "Reports", "Takes"])
}

@Test func settingsSurviveARelaunch() async throws {
    let folders = AppFolders.temporary()
    let mode = VideoMode(source: .log2, width: 3840, height: 2160, rate: FrameRate(frames: 24_000, seconds: 1001),
                         codec: .proRes422HQ)
    let store = SettingsStore(folders: folders)
    store.update {
        $0.recordsSound = false
        $0.bytesPerSecond[mode.settingsKey] = 88_300_000.5
        $0.bytesPerSecond["failed take"] = .infinity
        $0.remember(.singleStream, for: mode, iosBuild: "24D45", works: false)
        $0.remember(.movieFile, for: mode, iosBuild: "24D45", works: true)
    }
    await store.flush()
    let again = SettingsStore(folders: folders)
    #expect(again.value == store.value)
    #expect(!again.wasReset && again.value.bytesPerSecond.count == 1)
    #expect(again.value.layouts(for: mode, iosBuild: "24D45", thatWork: false) == [.singleStream])
    #expect(again.value.layouts(for: mode, iosBuild: "24D45", thatWork: true) == [.movieFile])
    #expect(again.value.layouts(for: mode, iosBuild: "24E1", thatWork: false).isEmpty)
}

@Test func anOlderFileGetsDefaultsForNewSettings() throws {
    let settings = try SettingsStore.decode(Data(#"{"version": 0, "recordsSound": false, "gone": 1}"#.utf8))
    var expected = AppSettings()
    expected.recordsSound = false
    #expect(settings == expected)
}

@MainActor @Test func damagedSettingsDoNotStopTheLaunch() throws {
    let folders = AppFolders.temporary()
    try Data("{ not json".utf8).write(to: folders.settingsFile())
    try Data("older".utf8).write(to: folders.brokenSettingsFile())
    let model = AppModel(environment: .fake(folders: folders))
    var expected = AppSettings()
    expected.lookBar = LookBar()        // filled at the first launch, here with nothing
    #expect(model.settings.values == expected)
    #expect(model.banner.message != nil)
    #expect(try String(contentsOf: folders.brokenSettingsFile(), encoding: .utf8) == "{ not json")
    #expect(!SettingsStore(folders: folders).wasReset)
}

@Test func theOldDefaultsOfATestBuildAreChangedOnce() throws {
    let old = Data(#"{"version": 1, "makesFinishedCopies": true, "finishesPhotos": true, "desqueeze": 1.33, "showsGrid": true}"#.utf8)
    let settings = try SettingsStore.decode(old)
    #expect(!settings.makesFinishedCopies && !settings.finishesPhotos && settings.showsGrid)
    // From then on the person's choice stays.
    let new = Data(#"{"version": 2, "makesFinishedCopies": true, "finishesPhotos": true}"#.utf8)
    #expect(try SettingsStore.decode(new).makesFinishedCopies && SettingsStore.decode(new).finishesPhotos)
}

@MainActor @Test func screensAndQueuesShareTheSettings() async throws {
    let store = SettingsStore(folders: .temporary())
    let model = SettingsModel(store: store)
    model.recordsSound = false
    #expect(!store.value.recordsSound)
    store.update { $0.benchIOSBuild = "24D45" }
    try await eventually { model.benchIOSBuild == "24D45" }
    model.makesFinishedCopies = false
    #expect(store.value.benchIOSBuild == "24D45" && !store.value.recordsSound)
}
