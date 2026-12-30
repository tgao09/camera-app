import CamCore
import Foundation
import Testing
@testable import ProCam

/// The whole test bench on the fakes, with every measuring time cut to a fiftieth.
@MainActor private func makeModel(folders: AppFolders = .temporary(), pace: Double = 0.02, freeBytes: Int64 = 100_000_000_000) -> AppModel {
    let storage = FakeProStorage()
    let factory: RecorderFactory = { _, _ in FakeRecorder(storage: storage, writesFile: true) }
    var environment = AppEnvironment.fake(folders: folders)
    environment.proStorage = storage
    environment.recorderFactory = factory
    environment.camera = FakeCamera(recorderFactory: factory)
    environment.takeTools.freeBytes = { freeBytes }
    let model = AppModel(environment: environment)
    model.bench.tools = BenchTools(pace: pace) { lens, _ in
        CalibrationRecord(calibration: .builtIn(lens), iosBuild: DeviceInfo.iosBuild)
    }
    return model
}

@MainActor private func start(_ model: AppModel) async throws {
    model.sceneChanged(to: .active)
    try await eventually { model.camera.snapshot.phase == .running }
}

/// Does what a person does: taps Start, answers, and locks the phone when asked.
@MainActor private func goThrough(_ model: AppModel, seconds: Double) async throws {
    let bench = model.bench
    var hasLocked = false
    let end = ContinuousClock.now + .seconds(seconds)
    while bench.stage != .finished {
        guard ContinuousClock.now < end else { throw TimedOut() }
        if case .ready = bench.stage { bench.start(on: model) }
        if let question = bench.question, let first = question.options.first { bench.reply(first) }
        if bench.stage == .running(15), !hasLocked, bench.line.hasPrefix("Lock the phone now") {
            hasLocked = true
            model.sceneChanged(to: .background)
            // Longer than the camera needs to end the take, because the app must wait for the person.
            try await Task.sleep(for: .seconds(1))
            #expect(bench.stage == .running(15))
            model.sceneChanged(to: .active)
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

private struct Report: Decodable {
    var schema: Int
    var checks: [BenchCheckResult]
    var takes: [BenchTake]
}

private func decode(_ url: URL) throws -> Report {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(Report.self, from: Data(contentsOf: url))
}

/// Longer than other tests may take, because the pretend storage needs two seconds after each of its takes.
@MainActor @Test(.timeLimit(.minutes(2))) func theWholeBenchEndsInAReport() async throws {
    let model = makeModel(), bench = model.bench
    try await start(model)
    defer { model.sceneChanged(to: .background) }
    #expect(!bench.isOffered)       // a pretend camera has nothing to tell

    bench.open(on: model)
    #expect(bench.stage == .intro)
    bench.begin()
    #expect(bench.stage == .ready(1))
    try await goThrough(model, seconds: 100)

    let report = try decode(try await model.report.export())
    #expect(report.schema == 1)
    #expect(report.checks.map(\.id) == Array(0...15))
    let checks = Dictionary(uniqueKeysWithValues: report.checks.map { ($0.id, $0) })
    // The fake lists no formats and writes no real movies. What it can do has to pass.
    for id in [4, 5, 11] { #expect(checks[id]?.status == .passed, "check \(id): \(checks[id]?.errors ?? [])") }
    #expect(checks[1]?.status == .failed)
    #expect(checks[10]?.answer?.contains("Yes") == true)
    #expect(checks[13]?.values["mm24.bayer12.iso"]?.number == 200)
    #expect(checks[15]?.values["endReason"]?.text == "interrupted")
    // Three single takes, an open gate one and two tries of RAW, because the fake never writes a movie, and the one that was cut off.
    let makers = report.takes.map(\.check)
    for (id, count) in [(6, 1), (7, 1), (8, 1), (9, 3), (15, 1)] { #expect(makers.count { $0 == id } == count) }
    #expect(report.takes.allSatisfy { $0.readBack == nil && $0.readBackError != nil })

    // Only the first Log take is kept, and a RAW take only if its file can be read, which none of the fake's can.
    bench.close(on: model)
    try await eventually { model.takes.library.count == 1 }
    #expect(Set(model.takes.takes.map(\.plan.mode.source)) == [.log2])

    #expect(model.settings.benchIOSBuild == DeviceInfo.iosBuild)
    #expect(model.calibration.records[.wide24] != nil)
    #expect(!model.calibration.isOpen)
}

@MainActor @Test func skipStopsATakeAndLeavesTheCameraReady() async throws {
    let model = makeModel(pace: 1), bench = model.bench
    try await start(model)
    defer { model.sceneChanged(to: .background) }
    bench.open(on: model)
    #expect(model.finish.hold == .test)      // no finished copies while the phone is measured
    bench.begin()
    for _ in 1...5 { bench.skip() }
    #expect(bench.stage == .ready(6))
    bench.start(on: model)
    try await eventually { bench.line.hasPrefix("Recording.") }
    bench.skip()
    try await eventually { bench.stage == .ready(7) }
    #expect(bench.last?.status == .skipped)
    #expect(bench.file.takes.isEmpty)
    try await eventually { model.camera.snapshot.recording == .idle && model.camera.snapshot.phase == .running }
    #expect(bench.count(.skipped) == 6)

    // Nothing of the take is left behind.
    bench.close(on: model)
    #expect(model.finish.hold != .test)
    await model.takes.reload()
    #expect(model.takes.library.isEmpty)
}

@MainActor @Test func theBenchGoesOnAfterACrash() async throws {
    let folders = AppFolders.temporary()
    var file = BenchFile(startedAt: .now, running: 3)
    let movie = try folders.takes().appending(path: "A001.mov")
    try Data("half a movie".utf8).write(to: movie)
    file.unfinishedTake = ["\(movie.deletingLastPathComponent().lastPathComponent)/A001.mov"]
    file.view = BenchView(lookID: nil, showsZebras: true, showsHistogram: true, showsFalseColour: false)
    file.put(BenchCheckResult(id: 1, name: "Formats", status: .passed))
    file.put(BenchCheckResult(id: 2, name: "Controls", status: .passed))
    await BenchStore(folders: folders).save(file)

    let model = makeModel(folders: folders), bench = model.bench
    #expect(!FileManager.default.fileExists(atPath: movie.path))
    #expect(model.scopes.showsHistogram)
    #expect(bench.file.view == nil)
    #expect(bench.hasBegun)
    #expect(bench.nextID == 4)
    #expect(bench.file.result(of: 3)?.errors == ["The app closed during this check."])

    // Another iOS build starts from the beginning.
    let others = AppFolders.temporary()
    file.iosBuild = "older"
    await BenchStore(folders: others).save(file)
    #expect(!makeModel(folders: others).bench.hasBegun)
}

/// Without reserved space and with a full phone, recordings are left out. That is no fault of the camera.
@MainActor @Test(.timeLimit(.minutes(1))) func openGateIsSkippedWithoutSpace() async throws {
    let model = makeModel(freeBytes: 1_000_000_000), bench = model.bench
    try await start(model)
    defer { model.sceneChanged(to: .background) }
    let storage = try #require(model.environment.proStorage as? FakeProStorage)
    storage.setStatus(.notConfigured)
    bench.open(on: model)
    bench.begin()
    for _ in 1...8 { bench.skip() }
    bench.start(on: model)
    try await eventually { bench.stage == .ready(10) }
    #expect(bench.last?.status == .skipped)
    #expect(bench.last?.values["rawDual.skipped"]?.text != nil)
}

/// After a new version of the app, only what didn't pass has to be done again.
@MainActor @Test func onlyTheOpenChecksRunAgain() async throws {
    let folders = AppFolders.temporary()
    var file = BenchFile(startedAt: .now, finishedAt: .now)
    for check in BenchChecks.all {
        file.put(BenchCheckResult(id: check.id, name: check.name, status: [4, 8].contains(check.id) ? .failed : .passed))
    }
    await BenchStore(folders: folders).save(file)
    let model = makeModel(folders: folders), bench = model.bench
    try await start(model)
    defer { model.sceneChanged(to: .background) }
    bench.open(on: model)
    #expect(bench.openIDs == [4, 8])
    bench.beginAgain()
    #expect(bench.stage == .ready(4))
    bench.start(on: model)
    try await eventually { bench.stage == .ready(8) }
    #expect(bench.file.result(of: 4)?.status == .passed)
    // A skipped repetition keeps what the first one found.
    bench.skip()
    #expect(bench.stage == .finished)
    #expect(bench.file.result(of: 8)?.status == .failed)
    #expect(bench.file.checks.count == BenchChecks.all.count + 1)
    #expect(bench.openIDs == [8])
}

@MainActor @Test func aRepetitionEndedByHandKeepsTheOldResult() async throws {
    let folders = AppFolders.temporary()
    var file = BenchFile(startedAt: .now, finishedAt: .now)
    for check in BenchChecks.all {
        file.put(BenchCheckResult(id: check.id, name: check.name, status: check.id == 6 ? .failed : .passed))
    }
    await BenchStore(folders: folders).save(file)
    let model = makeModel(folders: folders, pace: 1), bench = model.bench
    try await start(model)
    defer { model.sceneChanged(to: .background) }
    bench.open(on: model)
    bench.beginAgain()
    bench.start(on: model)
    try await eventually { bench.line.hasPrefix("Recording.") }
    bench.skip()
    try await eventually { bench.stage == .finished }
    #expect(bench.file.result(of: 6)?.status == .failed)
}

@MainActor @Test func screenshotsOfTheBench() async throws {
    let model = makeModel(pace: 1), bench = model.bench
    try await start(model)
    defer { model.sceneChanged(to: .background) }
    bench.open(on: model)
    try await screenshot(model, "bench-start")
    bench.begin()
    try await screenshot(model, "bench-check")
    for _ in 1...9 { bench.skip() }
    try await screenshot(model, "bench-after-a-skip")
    bench.start(on: model)
    try await eventually { bench.line.hasPrefix("Measuring") }
    try await screenshot(model, "bench-running")
    bench.skip()
    try await eventually { bench.stage == .ready(11) }
    while case .ready = bench.stage { bench.skip() }
    try await screenshot(model, "bench-finished")
}
