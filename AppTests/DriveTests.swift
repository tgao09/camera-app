import CamCore
import Foundation
import Testing
@testable import ProCam

/// The app on fakes, with a drive that a test plugs in and out. Each movie is a few bytes, and counts as 5 seconds long.
@MainActor private struct DriveBench {
    let model: AppModel
    let drives: FakeExternalDrives
    let folders: AppFolders

    init(folders: AppFolders = .temporary(), drives: FakeExternalDrives = FakeExternalDrives()) {
        self.folders = folders
        self.drives = drives
        let storage = FakeProStorage()
        var environment = AppEnvironment.fake(folders: folders)
        environment.camera = FakeCamera(recorderFactory: { _, _ in FakeRecorder(storage: storage, writesFile: true) })
        environment.proStorage = storage
        environment.drives = drives
        environment.takeTools = TakeTools(freeBytes: { 100_000_000_000 },
                                          inspect: { _ in MovieFacts(seconds: 5, frames: 120) })
        model = AppModel(environment: environment)
    }

    var mode: VideoMode? { model.camera.snapshot.mode?.video }

    func run() async throws {
        model.sceneChanged(to: .active)
        try await eventually { model.screen.recordState == .ready && model.takes.secondsLeft != nil && !model.takes.isLoading }
    }

    /// Plugs the drive in and sends the takes there.
    func useDrive() async throws {
        try drives.plugIn()
        try await eventually { model.drive.state.drive != nil }
        await model.drive.choose(.drive)
        #expect(model.drive.isInUse)
    }

    func record() async throws {
        await model.takes.toggleRecording()
        try await eventually { if case .recording = model.takes.status { true } else { false } }
    }
}

@Suite(.serialized) @MainActor struct DriveTests {
    @Test(.timeLimit(.minutes(1))) func aTakeGoesToTheDriveAndItsDetailsStay() async throws {
        let bench = DriveBench(), model = bench.model
        try await bench.run()
        defer { model.sceneChanged(to: .background) }
        await model.drive.choose(.drive)
        #expect(model.settings.recordPlace == .fast)        // there is none yet
        try await bench.useDrive()

        try await bench.record()
        await model.takes.toggleRecording()
        try await eventually { model.takes.library.count == 1 }
        let take = try #require(model.takes.library.first)
        let file = try #require(take.drive)
        #expect(file.path == "DCIM/100APPLE/IMG_0001.MOV" && file.bookmark != nil)
        #expect(FileManager.default.fileExists(atPath: file.url.path))
        #expect(!FileManager.default.fileExists(atPath: take.movie.path))
        #expect(take.plan?.usesProStorage == false && take.plan?.fileName.hasSuffix("_LOG2.mov") == true)
        #expect(bench.drives.openCount == 0)
        await model.takes.reload()
        #expect(model.takes.library.first?.drive == file)

        // Removing the entry leaves the movie alone.
        try await model.takes.delete([take])
        #expect(model.takes.library.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.url.path))
    }

    @Test(.timeLimit(.minutes(1))) func highRatesNeedTheDrive() async throws {
        let bench = DriveBench(), model = bench.model
        try await bench.run()
        defer { model.sceneChanged(to: .background) }
        let fast = FormatChoice.standardMode(.log2, rate: FrameRate(frames: 120))
        #expect(!model.drive.modes(of: model.camera.snapshot.capabilities).contains(fast))
        try await bench.useDrive()
        #expect(model.drive.modes(of: model.camera.snapshot.capabilities).contains(fast))
        model.camera.setShutterAngle(180)
        model.choose(fast)
        try await eventually { bench.mode == fast }

        // The choice stays, the takes go to the phone, and the mode gives way.
        try bench.drives.unplug()
        try await eventually { bench.mode == FormatChoice.standardMode(.log2, rate: FrameRate(frames: 30)) }
        #expect(model.settings.recordPlace == .drive && !model.drive.isInUse)
        #expect(model.banner.message?.text == "The drive is gone. Takes go to the phone.")
        try bench.drives.plugIn()
        try await eventually { model.drive.isInUse }
    }

    @Test(.timeLimit(.minutes(1))) func anUnpluggedTakeIsSavedWhenTheDriveIsBack() async throws {
        let bench = DriveBench(), takes = bench.model.takes
        try await bench.run()
        defer { bench.model.sceneChanged(to: .background) }
        try await bench.useDrive()
        try await bench.record()
        try bench.drives.unplug()
        try await eventually { takes.status == .idle && takes.library.count == 1 }
        #expect(takes.takes.first?.endReason == TakeResult.driveLost)
        #expect(bench.model.banner.message?.text.contains("unplugged") == true)

        try bench.drives.plugIn()
        try await eventually(20) { takes.takes.first?.endReason == TakeResult.recovered }
        #expect(takes.takes.first?.durationSeconds == 5)
        try await eventually { bench.drives.openCount == 0 }
    }

    @Test(.timeLimit(.minutes(1))) func aCrashedTakeWaitsForItsDrive() async throws {
        let folders = AppFolders.temporary(), drives = FakeExternalDrives(access: .allowed)
        try drives.plugIn()
        let file = try await drives.nextMovie()
        try Data("half a movie".utf8).write(to: file.url)
        drives.close(file.url)
        let plan = TakePlan(mode: FakeCamera.log2Mode, stop: .mm24, fileName: "", usesProStorage: false, recordsAudio: true)
        let draft = TakeSidecar(plan: plan, startedAt: .now, appBuild: "1", phoneModel: "", iosVersion: "", calibration: nil,
                                whiteBalance: .init(request: .auto, kelvin: 5600, tint: 0))
        _ = try await TakeStore(folders: folders).open(draft, on: file)
        try drives.unplug()

        let bench = DriveBench(folders: folders, drives: drives), takes = bench.model.takes
        try await eventually { takes.library.count == 1 && !takes.isLoading }
        #expect(takes.takes.isEmpty && bench.model.banner.message == nil)
        try drives.plugIn()
        try await eventually(20) { takes.takes.first?.endReason == TakeResult.recovered }
    }

    @Test(.timeLimit(.minutes(1))) func aFullDriveOffersThePhone() async throws {
        let bench = DriveBench(), model = bench.model
        try await bench.run()
        defer { model.sceneChanged(to: .background) }
        try await bench.useDrive()
        bench.drives.setFree(3_000_000_000)
        try await eventually { model.takes.fixes == [.recordToPhone] }
        #expect(model.takes.blockedReason == RecordGate.Reason.driveLow.text)
        await model.drive.chooseInsidePhone()
        try await eventually { model.takes.blockedReason == nil }
        #expect(model.settings.recordPlace == .fast)
    }

    @Test(.timeLimit(.minutes(1))) func thePlaceInsideThePhonePicksTheCodec() async throws {
        let bench = DriveBench(), model = bench.model
        try await bench.run()
        defer { model.sceneChanged(to: .background) }
        await model.drive.choose(.phone)
        try await eventually { bench.mode?.codec == .hevc10 }
        #expect(model.settings.recordPlace == .phone)
        await model.drive.choose(.fast)
        try await eventually { bench.mode?.codec == .proRes422LT }
    }

    @Test(.timeLimit(.minutes(1))) func phoneAtAHighRateMeansHEVC() async throws {
        let bench = DriveBench(), model = bench.model
        try await bench.run()
        defer { model.sceneChanged(to: .background) }
        try await bench.useDrive()
        let fast = FormatChoice.standardMode(.log2, rate: FrameRate(frames: 120))
        model.choose(fast)
        try await eventually { bench.mode == fast }
        await model.drive.choose(.phone)
        model.drive.leaveDriveMode()        // what the clock does once a second
        try await eventually { bench.mode?.codec == .hevc10 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(bench.mode?.codec == .hevc10 && model.settings.recordPlace == .phone)
    }

    @Test(.timeLimit(.minutes(1))) func anotherDriveDoesntHaveTheTake() async throws {
        let bench = DriveBench(), takes = bench.model.takes
        try await bench.run()
        defer { bench.model.sceneChanged(to: .background) }
        try await bench.useDrive()
        try await bench.record()
        try bench.drives.unplug()
        try await eventually { takes.status == .idle && takes.library.count == 1 }
        // The same file name, on a drive with another id.
        try bench.drives.plugIn(ExternalDrive(id: "other", name: "Other", freeBytes: 500_000_000_000))
        try await Task.sleep(for: .seconds(4))
        #expect(takes.takes.first?.endReason == TakeResult.driveLost)
        #expect(bench.drives.openCount == 0)
    }

    @Test(.timeLimit(.minutes(1))) func aRefusedDriveIsntUsed() async throws {
        let bench = DriveBench(drives: FakeExternalDrives(answer: .denied))
        try bench.drives.plugIn()
        try await eventually { bench.model.drive.state.drive != nil }
        await bench.model.drive.choose(.drive)
        #expect(bench.model.settings.recordPlace == .fast)
        #expect(bench.model.banner.message?.text.contains("may not use the drive") == true)
    }
}
