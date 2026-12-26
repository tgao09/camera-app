import CamCore
import Foundation
import Testing
@testable import ProCam

/// The report as a reader sees it.
private struct ReportFile: Decodable {
    struct App: Decodable {
        var version: String, build: String, commit: String, filmEngine: String, fakeParts: [String]
    }
    var schema: Int
    var app: App
    var device: DeviceInfo
    var proStorage: ProStorageState
    var camera: CameraDiagnostics
    var formats: [FormatRecord]
    var checks: [[String: String]]
    var takes: [String]
    var calibration: [LensCalibration]
    var settings: AppSettings
    var log: [String]
}

@MainActor @Test func aReportRoundTrips() async throws {
    let folders = AppFolders.temporary()
    let environment = AppEnvironment.fake(folders: folders)
    let model = AppModel(environment: environment)
    let measured = LensCalibration.builtIn(.tele100)
    model.report.store.set(.calibration, [measured])
    model.report.store.set(.checks, [["name": "Formats"]])
    let url = try await model.report.export()
    let reports = try folders.reports()
    #expect(url.deletingLastPathComponent().path == reports.path)

    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let report = try decoder.decode(ReportFile.self, from: Data(contentsOf: url))
    let diagnostics = await environment.camera.diagnostics()
    #expect(report.schema == 1)
    #expect(report.app.version == AppInfo.version)
    #expect(report.app.fakeParts == environment.fakeParts)
    #expect(report.device.model != "unknown" && report.device.iosBuild != "unknown")
    #expect(report.proStorage == environment.proStorage.state)
    #expect(report.formats == diagnostics.formats)
    #expect(report.camera.layout == diagnostics.layout)
    #expect(report.checks == [["name": "Formats"]])
    #expect(report.calibration == [measured])
    #expect(report.settings == model.settings.values)
}

@Test func oddNumbersAndBrokenSectionsDoNotStopAReport() throws {
    struct Broken: Encodable, Sendable {
        struct Refused: Error {}
        func encode(to encoder: any Encoder) throws { throw Refused() }
    }
    let folder = try AppFolders.temporary().reports()
    let store = ReportStore()
    store.set(.checks, [Double.nan])
    store.set(.settings, Broken())
    let first = try store.export(to: folder)
    let second = try store.export(to: folder, date: .now)
    #expect(first != second)
    let file = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: first)) as? [String: Any])
    #expect(file["checks"] as? [String] == ["nan"])
    #expect(file["settings"] == nil)
    #expect(file["takes"] as? [String] == [])
}

@Test func onlyAnUncleanStopCountsAsACrash() async throws {
    let folders = AppFolders.temporary()
    let first = RunMarker(folders: folders)
    first.begin()
    let atFirst = await first.crashedRun()
    #expect(atFirst == nil)

    let second = RunMarker(folders: folders)
    second.begin()
    let crashed = await second.crashedRun()
    #expect(crashed?.version == AppInfo.version)
    second.end()
    second.begin()
    second.endNow()

    let third = RunMarker(folders: folders)
    third.begin()
    let afterCleanStop = await third.crashedRun()
    #expect(afterCleanStop == nil)
}

@MainActor @Test func aCrashOffersTheReport() async throws {
    let folders = AppFolders.temporary()
    RunMarker(folders: folders).begin()
    let file = try folders.runMarkerFile()
    try await eventually { FileManager.default.fileExists(atPath: file.path) }
    let model = AppModel(environment: .fake(folders: folders))
    try await eventually { model.report.offersReport }
}

@MainActor @Test func theFirstPhaseAtLaunchKeepsTheMarker() async throws {
    let folders = AppFolders.temporary()
    let model = AppModel(environment: .fake(folders: folders))
    let file = try folders.runMarkerFile()
    model.sceneChanged(to: .background)
    try await eventually { FileManager.default.fileExists(atPath: file.path) }
    model.sceneChanged(to: .active)
    model.sceneChanged(to: .background)
    try await eventually { !FileManager.default.fileExists(atPath: file.path) }
}
