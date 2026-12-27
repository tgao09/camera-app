import CamCore
import Foundation
import SwiftUI
import SwiftUI
import Testing
@testable import ProCam

/// The whole app on fakes. The recorder writes a few bytes in place of each movie, and `inspect` says how long it is.
@MainActor private struct Bench {
    let model: AppModel
    let camera: FakeCamera
    let storage: FakeProStorage
    let folders: AppFolders

    init(folders: AppFolders = .temporary(), storage: FakeProStorage = FakeProStorage(), freeBytes: Int64? = 100_000_000_000,
         movieSeconds: Double = 5) {
        self.folders = folders
        self.storage = storage
        camera = FakeCamera(recorderFactory: { _, _ in FakeRecorder(storage: storage, writesFile: true) })
        var environment = AppEnvironment.fake(folders: folders)
        environment.camera = camera
        environment.proStorage = storage
        environment.takeTools = TakeTools(freeBytes: { freeBytes },
                                          inspect: { _ in MovieFacts(seconds: movieSeconds, frames: Int(movieSeconds * 24)) })
        model = AppModel(environment: environment)
    }

    func run() async throws {
        model.sceneChanged(to: .active)
        try await eventually { model.screen.recordState == .ready && model.takes.secondsLeft != nil && !model.takes.isLoading }
    }

    /// Starts a take and waits for its first frames.
    func record() async throws {
        await model.takes.toggleRecording()
        try await eventually { if case .recording = model.takes.status { true } else { false } }
    }

    var recordedSeconds: Double { if case .recording(let seconds, _) = model.takes.status { seconds } else { 0 } }

    func files() throws -> [String] {
        let all = try folders.allTakes()
        return try FileManager.default.subpathsOfDirectory(atPath: all.path).filter { $0.contains(".") }.sorted()
    }

    func details(of take: LibraryTake?) throws -> TakeSidecar {
        try TakeSidecar(jsonData: Data(contentsOf: #require(take?.sidecar)))
    }
}

private func draft(_ mode: VideoMode = FakeCamera.log2Mode) -> TakeSidecar {
    TakeSidecar(plan: TakePlan(mode: mode, stop: .mm24, fileName: "", usesProStorage: true, recordsAudio: true),
                startedAt: .now, appBuild: "1", phoneModel: "", iosVersion: "", calibration: nil,
                whiteBalance: .init(request: .auto, kelvin: 5600, tint: 0))
}

@Suite(.serialized) @MainActor struct TakeTests {
    @Test(.timeLimit(.minutes(1))) func aTakeLeavesAMovieAndItsDetails() async throws {
        let bench = Bench(), model = bench.model
        let look = Look(id: "cube.test", name: "Test", kind: .cube(file: "test.cube", input: .appleLog2))
        model.looks.videoLook = look
        model.settings.framingGuides = [.r239, .r1x1]
        model.scopes.desqueeze = 1.33
        model.settings.makesFinishedCopies = false      // the movies of these takes are only a few bytes
        try await bench.run()
        defer { model.sceneChanged(to: .background) }

        try await bench.record()
        // The details are on the disk while the take runs, and say that it has no ending yet.
        let sidecar = try #require(try bench.files().first { $0.hasSuffix(".json") })
        let started = try TakeSidecar(jsonData: Data(contentsOf: bench.folders.allTakes().appending(path: sidecar)))
        #expect(!started.isFinished)
        model.camera.setISO(.manual(800))
        try await eventually { model.camera.snapshot.readout?.iso == 800 }
        // More than half a second of frames with the new value.
        let before = bench.recordedSeconds
        try await eventually { bench.recordedSeconds > before + 0.5 }
        await model.takes.toggleRecording()

        #expect(model.takes.status == .idle)
        #expect(model.takes.library.count == 1)
        let details = try bench.details(of: model.takes.library.first)
        #expect(details.result?.endReason == "user")
        #expect(details.plan.look == look)
        #expect(details.plan.framing == .r239)
        #expect(details.plan.squeeze == 1.33)
        #expect(details.plan.id == started.plan.id)
        #expect(details.exposures.map(\.iso) == [100, 800])
        #expect(details.exposures.first?.ptsSeconds == details.result?.firstFrame?.ptsSeconds)
        let names = try bench.files()
        #expect(names.count == 2)
        #expect(names.contains { $0.hasSuffix(details.plan.fileName) })
        #expect(details.plan.fileName.hasPrefix("A001_") && details.plan.fileName.hasSuffix("_24mm_LOG2.mov"))

        // The refill runs by itself, and the next press waits for it.
        try await bench.record()
        #expect(bench.storage.state.remainingBytes > 39_000_000_000)
        await model.takes.toggleRecording()
        #expect(try bench.files().count == 4)
        #expect(model.takes.library.first?.movie.lastPathComponent.hasPrefix("A002_") == true)
    }

    @Test(.timeLimit(.minutes(1))) func fullStorageStopsTheTake() async throws {
        let bench = Bench()
        try await bench.run()
        defer { bench.model.sceneChanged(to: .background) }
        try await bench.record()
        bench.storage.use(bytes: bench.storage.state.remainingBytes - 900_000_000)
        try await eventually { bench.model.takes.library.count == 1 }
        #expect(bench.model.takes.takes.first?.endReason == "storageLow")
        #expect(bench.model.banner.message?.text.contains("almost full") == true)
        try await eventually { bench.storage.state.remainingBytes == FakeProStorage.fullBytes }
    }

    @Test(.timeLimit(.minutes(1))) func aTakeThatTheCameraEndsIsKept() async throws {
        let bench = Bench()
        try await bench.run()
        defer { bench.model.sceneChanged(to: .background) }
        try await bench.record()
        await bench.camera.endTake(reason: "thermal")
        try await eventually { bench.model.takes.library.count == 1 && bench.model.takes.status == .idle }
        #expect(try bench.details(of: bench.model.takes.library.first).result?.endReason == "thermal")
        #expect(bench.model.banner.message?.text.contains("too hot") == true)

        // Without a result, the file itself is asked.
        try await bench.record()
        await bench.camera.loseTake()
        try await eventually { bench.model.takes.library.count == 2 }
        #expect(try bench.details(of: bench.model.takes.library.first).result?.endReason == TakeResult.recovered)

        // Leaving the app ends the take as well.
        try await bench.record()
        bench.model.sceneChanged(to: .background)
        try await eventually { bench.model.takes.library.count == 3 }
        #expect(try bench.details(of: bench.model.takes.library.first).result?.endReason == "interrupted")
    }

    @Test(.timeLimit(.minutes(1))) func aCrashLeavesTheTakes() async throws {
        let folders = AppFolders.temporary(), store = TakeStore(folders: folders)
        // Two takes without an ending. Only the first has a movie.
        let kept = try await store.open(draft())
        try Data("half a movie".utf8).write(to: kept.movie)
        let lost = try await store.open(draft())
        #expect(lost.movie.lastPathComponent.hasPrefix("A002_"))

        let bench = Bench(folders: folders)
        try await eventually { bench.model.banner.message != nil }
        #expect(bench.model.banner.message?.text == "One take recovered. One take left no file.")
        #expect(bench.model.takes.library.map(\.movie.lastPathComponent) == [kept.movie.lastPathComponent])
        let result = try #require(bench.model.takes.takes.first)
        #expect(result.endReason == TakeResult.recovered && result.durationSeconds == 5 && result.videoFrames == 120)
        #expect(try Data(contentsOf: kept.movie) == Data("half a movie".utf8))
        #expect(try bench.files().count == 3)

        // It is said once.
        let next = Bench(folders: folders)
        try await eventually { next.model.takes.library.count == 1 && !next.model.takes.isLoading }
        try await Task.sleep(for: .milliseconds(200))
        #expect(next.model.banner.message == nil)
    }

    @Test(.timeLimit(.minutes(1))) func aFileThatComesLateIsStillRecovered() async throws {
        let folders = AppFolders.temporary()
        let place = try await TakeStore(folders: folders).open(draft())
        let first = Bench(folders: folders)
        try await eventually { first.model.banner.message != nil }
        try Data("movie".utf8).write(to: place.movie)
        let next = Bench(folders: folders)
        try await eventually { next.model.banner.message != nil }
        #expect(next.model.takes.takes.first?.endReason == TakeResult.recovered)
    }

    @Test(.timeLimit(.minutes(1))) func aShortRestIsKeptButNoTake() async throws {
        let folders = AppFolders.temporary(), store = TakeStore(folders: folders)
        let place = try await store.open(draft())
        try Data("x".utf8).write(to: place.movie)
        let bench = Bench(folders: folders, movieSeconds: 0.5)
        try await eventually { bench.model.banner.message != nil }
        #expect(bench.model.takes.takes.first?.hasPicture == false)
        #expect(FileManager.default.fileExists(atPath: place.movie.path))
    }

    @Test(.timeLimit(.minutes(1))) func theButtonOffersAWayOut() async throws {
        let bench = Bench(storage: FakeProStorage(remainingBytes: 1_500_000_000)), takes = bench.model.takes
        bench.model.sceneChanged(to: .active)
        defer { bench.model.sceneChanged(to: .background) }
        try await eventually { takes.blockedReason != nil && bench.model.camera.snapshot.phase == .running }
        #expect(takes.fixes == [.refill, .recordHEVC])
        await takes.toggleRecording()
        #expect(takes.status == .idle)
        #expect(try bench.files().isEmpty)

        await takes.recordHEVC()
        try await eventually { bench.model.screen.recordState == .ready }
        try await bench.record()
        await takes.toggleRecording()
        #expect(takes.takes.first?.plan.mode.codec == .hevc10)
        #expect(takes.takes.first?.plan.usesProStorage == false)
        #expect(bench.storage.state.remainingBytes == 1_500_000_000)
    }

    @Test(.timeLimit(.minutes(1))) func aFullPhoneBlocksHEVC() async throws {
        let bench = Bench(freeBytes: 3_000_000_000)
        try await bench.run()
        defer { bench.model.sceneChanged(to: .background) }
        await bench.model.takes.recordHEVC()
        try await eventually { bench.model.takes.fixes == [.freeUpSpace] }
        #expect(bench.model.takes.blockedReason == RecordGate.Reason.diskLow.text)
    }

    @Test(.timeLimit(.minutes(1))) func renameAndDeleteTouchOnlyTheirTake() async throws {
        let folders = AppFolders.temporary(), store = TakeStore(folders: folders)
        var places: [TakePlace] = []
        for _ in 0..<2 {
            var place = try await store.open(draft())
            try Data("movie".utf8).write(to: place.movie)
            place.record.result = TakeResult(plan: place.record.plan, startedAt: .now, durationSeconds: 5, videoFrames: 120,
                                             droppedFrames: 0, failedAppends: 0, bytes: 5, firstFrame: nil, endReason: "user")
            try await store.save(place.record, to: place.sidecar)
            places.append(place)
        }
        let stem = places[1].sidecar.deletingPathExtension().lastPathComponent
        let copy = places[1].movie.deletingLastPathComponent().appending(path: "\(stem)_LOOK-day250.mov")
        try Data("copy".utf8).write(to: copy)

        let bench = Bench(folders: folders), takes = bench.model.takes
        try await eventually { takes.library.count == 2 && !takes.isLoading }
        let first = try #require(takes.library.first)
        #expect(first.copies.map(\.lastPathComponent) == [copy.lastPathComponent] && first.bytes == 9)
        try await takes.rename(first, to: "Beach / day 1")
        let renamed = try #require(takes.library.first)
        #expect(renamed.title == "Beach - day 1" && renamed.copies.count == 1)
        #expect(try bench.details(of: renamed).plan.fileName == renamed.movie.lastPathComponent)

        try await takes.delete([renamed], keepsCopies: true)
        let rest = try #require(takes.library.first)
        #expect(!rest.isCleanTake && rest.movie.lastPathComponent == copy.lastPathComponent && rest.plan != nil)
        try await takes.delete([rest])
        #expect(takes.library.map(\.movie.lastPathComponent) == [places[0].movie.lastPathComponent])
        #expect(try bench.files().count == 2)
    }

    @Test(.timeLimit(.minutes(1))) func anotherLookIsKeptWithTheTake() async throws {
        let bench = Bench()
        try await bench.run()
        try await bench.record()
        await bench.model.takes.toggleRecording()
        try await eventually { bench.model.takes.library.count == 1 && bench.model.takes.status == .idle }
        let take = try #require(bench.model.takes.library.first)
        let look = Look.log(LookEffects(halation: 0.5))
        try await bench.model.takes.setLook(look, of: take)
        #expect(bench.model.takes.library.first?.plan?.look == look)
        await bench.model.takes.reload()
        #expect(bench.model.takes.library.first?.plan?.look == look && bench.model.takes.library.first?.movie == take.movie)
    }

    @Test func photosAndVideosShareTheirDays() throws {
        let folder = URL(filePath: "/x/Takes"), start = Date(timeIntervalSince1970: 1_798_000_000)
        func take(_ day: String, _ name: String, _ minutes: Double) -> LibraryTake {
            LibraryTake(movie: folder.appending(path: "\(day)/\(name).mov"), date: start + minutes * 60, day: day, bytes: 1)
        }
        let takes = [take("2026-12-27", "c", 1500), take("2026-12-26", "b", 20), take("2026-12-26", "a", 10)]
        let days = LibraryItem.days(photos: [], takes: takes, filter: .all)
        #expect(days.map(\.id) == ["2026-12-27", "2026-12-26"] && days.last?.items.map(\.title) == ["b", "a"])
        #expect(LibraryItem.days(photos: [], takes: takes, filter: .photos).isEmpty)
        #expect(days.first?.items.first?.original == takes[0].movie)
    }

    @Test func takesStayOutOfBackups() async throws {
        let folders = AppFolders.temporary()
        await TakeStore(folders: folders).excludeFromBackup()
        let values = try folders.allTakes().resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }
}

/// Called at the end of the other screenshots, because only one test at a time can turn the phone.
@MainActor func takeScreenshotOfTheLibrary() async throws {
    let bench = Bench()
    bench.model.settings.makesFinishedCopies = true
    bench.model.looks.videoLook = Look(id: "cube.test", name: "Neutral 709", kind: .cube(file: "bundle:neutral709.cube", input: .appleLog2))
    try await bench.run()
    defer { bench.model.sceneChanged(to: .background) }
    // The movies are only a few bytes. The copies stay in the queue, and the picture shows it.
    bench.model.finish.appWentToBackground()
    for _ in 0..<2 {
        try await bench.record()
        await bench.model.takes.toggleRecording()
    }
    try await bench.model.takes.rename(#require(bench.model.takes.library.last), to: "Beach")
    #expect(bench.model.finish.queue.jobs.count == 2)
    bench.model.screen.sheet = .library
    try await screenshot(bench.model, "library")
    // Smaller than on the phone, so that all of it fits into one picture.
    let take = try #require(bench.model.takes.library.first)
    try await screenshot(bench.model, "export", other: AnyView(
        MakeCopyScreen(model: bench.model, take: take).frame(width: 700, height: 960).scaleEffect(0.4)))
}
