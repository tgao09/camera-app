import CamCore
import Foundation
import Observation
import UIKit

/// Record state, time left, the take list. Watches the storage once a second, and starts and stops takes through
/// `TakeCoordinator`.
@MainActor @Observable final class TakesModel {
    var status = RecorderStatus.idle
    var secondsLeft: Double?              // nil = not known yet
    /// Why the record button is off, in plain words. nil = ready.
    var blockedReason: String?
    /// What helps against `blockedReason`, the best first.
    private(set) var fixes: [RecordGate.Fix] = []
    private(set) var isRefilling = false

    /// Every take on the phone, newest first.
    private(set) var library: [LibraryTake] = []
    private(set) var isLoading = false
    /// The first look into the folders is over, and takes from a crash are recovered. The finishing queue waits for it.
    private(set) var hasLoaded = false
    /// Why the last look into the folders failed. The library shows it, because the banner is under its sheet.
    var loadProblem: String?
    /// Free space for files outside Pro Video Storage.
    private(set) var freeBytes: Int64?

    /// The results of all takes that have one, newest first.
    var takes: [TakeResult] { library.compactMap(\.result) }

    /// The plan of the take that is being recorded, from just before its start.
    private(set) var runningPlan: TakePlan?
    /// Whether the look goes into the file, of this take or, when none is running, of the next one.
    var bakesLook: Bool { runningPlan?.bakesLook ?? baked.isReady }
    /// Said when someone tries to change the look of such a take.
    static let bakedLookStays = "This take keeps the look it began with. Change it after the take."
    /// The look that the running take gets into its file. nil = its file is clean, or there is none.
    var bakedLook: Look? { runningPlan.flatMap { $0.bakesLook ? $0.look : nil } }

    /// Called with every take that has a picture and a file. The finishing queue listens here.
    @ObservationIgnored var onFinished: @MainActor (LibraryTake) -> Void = { _ in }
    /// Gets every frame and notes the exposure during a take.
    var consumer: any FrameConsumer { coordinator.exposures }

    private enum Phase { case idle, starting, running, stopping }
    @ObservationIgnored private var phase = Phase.idle { didSet { drive.isTakeRunning = phase != .idle } }
    /// Where the running take goes. nil = none is running.
    @ObservationIgnored private var runningPlace: RecordPlace?
    /// The camera as this model last heard of it.
    @ObservationIgnored private var seen = CameraSnapshot()
    @ObservationIgnored private var timeLeft = TimeLeftClock()
    @ObservationIgnored private var busySince: ContinuousClock.Instant?
    @ObservationIgnored private var armedSince: ContinuousClock.Instant?
    @ObservationIgnored private var refillingSince: ContinuousClock.Instant?
    @ObservationIgnored private var backgroundTime: BackgroundTime?
    /// The drive that was already searched for lost takes.
    @ObservationIgnored private var knownDrive: String?
    @ObservationIgnored private var isRecovering = false
    @ObservationIgnored private var wantsRecovery = false

    @ObservationIgnored let drive: ExternalDriveModel
    @ObservationIgnored private let coordinator: TakeCoordinator
    @ObservationIgnored private let store: TakeStore
    @ObservationIgnored private let tools: TakeTools
    @ObservationIgnored private let camera: any CameraControlling
    @ObservationIgnored private let storage: any ProStorageProviding
    @ObservationIgnored private let settings: SettingsModel
    @ObservationIgnored private let looks: LooksModel
    @ObservationIgnored private let calibration: CalibrationModel
    @ObservationIgnored private let baked: BakedLookModel
    @ObservationIgnored private let banner: BannerModel

    /// How long the reserved space may be busy before the button says so. Longer than a normal refill's start.
    private static let busyPatience = Duration.seconds(5)
    /// A camera that sends no picture for this long after the start won't send one any more.
    private static let armingPatience = Duration.seconds(8)

    init(environment: AppEnvironment, settings: SettingsModel, looks: LooksModel, calibration: CalibrationModel,
         drive: ExternalDriveModel, baked: BakedLookModel, banner: BannerModel) {
        camera = environment.camera
        storage = environment.proStorage
        tools = environment.takeTools
        store = TakeStore(folders: environment.folders)
        coordinator = TakeCoordinator(camera: camera, store: store, tools: tools, drives: environment.drives)
        self.drive = drive
        self.baked = baked
        self.settings = settings
        self.looks = looks
        self.calibration = calibration
        self.banner = banner
        follow()
        drive.onChange = { [weak self] in self?.driveChanged() }
        Task {
            await self.openLibrary()
            // A drive that was there before this model. A later one comes through `driveChanged`.
            if self.drive.state.isUsable { await self.recoverFromDrive() }
        }
    }

    // MARK: Watching

    private func follow() {
        Task { [weak self, camera] in
            for await snapshot in await camera.snapshots() {
                guard let self else { return }
                self.receive(snapshot)
            }
        }
        Task { [weak self, storage] in
            for await _ in storage.states() {
                guard let self else { return }
                self.refresh()
                if self.isFull { Task { await self.stop(reason: "storageLow") } }
            }
        }
        Task { [weak self] in
            while await self?.tick() != nil { try? await Task.sleep(for: .seconds(1)) }
        }
    }

    private func receive(_ snapshot: CameraSnapshot) {
        let hasNewMode = snapshot.mode != seen.mode || snapshot.capabilities != seen.capabilities
        seen = snapshot
        if hasNewMode {
            timeLeft.reset()
            refresh()
        }
        guard phase == .running, let runningID else { return }
        if let ended = snapshot.endedTake, ended.plan.id == runningID {
            Task { await self.cameraEnded(ended) }
            return
        }
        switch snapshot.recording {
        case .arming, .recording, .finishing: if status != snapshot.recording { status = snapshot.recording }
        // It may be an old snapshot from before the take, so ask again.
        case .idle, .failed: Task { await self.checkIsStillRunning() }
        }
    }

    private func tick() async {
        // Before the free space is asked for, which can take a moment and says nothing about the reserved space.
        if isFull { await stop(reason: "storageLow") }
        await readFreeBytes()
        drive.refresh()
        drive.leaveDriveMode()
        await checkDrive()
        if phase == .running, runningPlace == .drive { await coordinator.bookmarkDriveFile() }
        if phase == .running {
            if isFull {
                await stop(reason: "storageLow")
            } else if status == .arming, let armedSince, armedSince.duration(to: .now) > Self.armingPatience {
                Log.error(.record, "no picture arrived for the take")
                await stop(reason: "error: no frames")
            } else {
                // Also finds a take that ended without a word.
                await checkIsStillRunning()
            }
        }
        refresh()
    }

    private func driveChanged() {
        refresh()
        Task {
            await checkDrive()
            if isFull { await stop(reason: "storageLow") }
        }
        // Not after every change of its free space.
        let id = drive.state.isUsable ? drive.state.drive?.id : nil
        defer { knownDrive = id }
        if let id, id != knownDrive { Task { await recoverFromDrive() } }
    }

    /// Ends the take whose drive was unplugged.
    private func checkDrive() async {
        guard phase == .running, let file = coordinator.running?.record.drive, drive.state.drive?.id != file.driveID else { return }
        await stop(reason: TakeResult.driveLost)
    }

    /// The running take has to end now.
    private var isFull: Bool {
        guard phase == .running, case .stopNow = gate(for: runningMode, isRecording: true) else { return false }
        return true
    }

    /// Asks the phone away from the main thread, because the answer can take a moment.
    private func readFreeBytes() async {
        let ask = tools.freeBytes
        let new = await Task.detached(priority: .utility) { ask() }.value
        if new != freeBytes { freeBytes = new }
    }

    private var runningID: UUID? { coordinator.running?.record.plan.id }
    private var videoMode: VideoMode? { if case .video(let mode) = seen.mode { mode } else { nil } }
    private var runningMode: VideoMode? { coordinator.running?.record.plan.mode ?? videoMode }

    private func gate(for mode: VideoMode?, isRecording: Bool) -> RecordGate? {
        mode.map {
            let place = place(for: $0)
            return RecordGate.check(mode: $0, usesProStorage: place == .fast, storage: storage.state,
                                    freeDiskBytes: freeBytes(at: place) ?? .max, isDrive: place == .drive,
                                    measuredBytesPerSecond: bytesPerSecond(of: $0), isRecording: isRecording)
        }
    }

    private func bytesPerSecond(of mode: VideoMode) -> Double? {
        bakesLook && mode.canBakeLook ? StorageEstimate.bakedBytesPerSecond(mode, desqueeze: Anamorphic.factor(settings.desqueeze))
            : settings.bytesPerSecond[mode.settingsKey]
    }

    private func place(for mode: VideoMode) -> RecordPlace { runningPlace ?? drive.place(for: mode) }

    private func freeBytes(at place: RecordPlace) -> Int64? {
        place == .drive ? drive.state.drive?.freeBytes : freeBytes
    }

    /// Brings the time left and the reason beside the button up to date.
    private func refresh() {
        let isRecording = phase == .running || phase == .stopping
        let mode = isRecording ? runningMode : videoMode
        var left: Double?, reason: String?, offers: [RecordGate.Fix] = []
        let now = ContinuousClock.now
        switch gate(for: mode, isRecording: isRecording) {
        case nil:
            break
        case .ready(let seconds):
            // Without a number for the free space there is nothing honest to show.
            let isKnown = mode.map(place).map { $0 == .fast || freeBytes(at: $0) != nil } ?? false
            left = timeLeft.secondsLeft(isKnown ? seconds : nil, now: Self.seconds(now))
        case .stopNow:
            left = 0
        case .blocked(.busy, let fixes):
            let since = busySince ?? now
            busySince = since
            left = secondsLeft
            if since.duration(to: now) >= Self.busyPatience { (reason, offers) = (RecordGate.Reason.busy.text, fixes) }
        case .blocked(let why, let fixes):
            (left, reason, offers) = (0, why.text, fixes)
        }
        if case .blocked(.busy, _) = gate(for: mode, isRecording: isRecording) {} else { busySince = nil }
        if hevcMode == nil { offers.removeAll { $0 == .recordHEVC } }

        // Only real changes, because each one redraws the screen.
        if secondsLeft != left { secondsLeft = left }
        if blockedReason != reason { blockedReason = reason }
        if fixes != offers { fixes = offers }
    }

    private static let clockStart = ContinuousClock.now
    private static func seconds(_ instant: ContinuousClock.Instant) -> Double {
        clockStart.duration(to: instant) / .seconds(1)
    }

    // MARK: Recording

    /// What the record button and the volume buttons do.
    func toggleRecording() async {
        switch phase {
        case .idle: await start()
        case .running: await stop(reason: "user")
        case .starting, .stopping: break
        }
    }

    private func start() async {
        phase = .starting
        status = .arming
        await readFreeBytes()
        await waitForStorage()
        // Read after the wait: the press may have come right after a change of mode.
        guard let mode = videoMode, case .ready = gate(for: mode, isRecording: false) else {
            let isBusy = storage.state.status == .busy
            endPhase()
            // The wait has just used up the patience.
            if isBusy { busySince = ContinuousClock.now - Self.busyPatience }
            refresh()
            if let blockedReason { banner.show(blockedReason) }
            return
        }
        let place = drive.place(for: mode)
        guard !mode.needsDrive || place == .drive else {
            endPhase()
            refresh()
            banner.show("\(mode.rate.label) frames a second need the drive.")
            return
        }
        drive.announce()        // the drive may have gone since the press
        do {
            runningPlace = place
            let draft = draft(mode, place)
            runningPlan = draft.plan
            let problem = try await coordinator.start(draft, onDrive: place == .drive)
            phase = .running
            armedSince = .now
            if let problem { banner.show("The take runs, but its details couldn’t be saved. \(problem)") }
            // The camera may have been quicker than this, and so may a hand at the cable.
            await checkIsStillRunning()
            await checkDrive()
        } catch {
            endPhase()
            refresh()
            banner.show(error)
        }
    }

    /// A refill starts after every take, and the next one can't start while iOS moves the space around.
    private func waitForStorage() async {
        guard let mode = videoMode, drive.place(for: mode) == .fast else { return }
        let end = ContinuousClock.now + Self.busyPatience
        // iOS takes a moment to say that it is busy, so a refill that has only just begun counts as well.
        while ContinuousClock.now < end, storage.state.status == .busy || refillIsNew {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private var refillIsNew: Bool { refillingSince.map { $0.duration(to: .now) < .milliseconds(500) } ?? false }

    private func draft(_ mode: VideoMode, _ place: RecordPlace) -> TakeSidecar {
        let plan = TakePlan(mode: mode, stop: seen.stop, fileName: "", usesProStorage: place == .fast,
                            recordsAudio: settings.recordsSound, look: looks.videoLook, bakesLook: baked.isReady, framing: settings.framingGuides.main,
                            squeeze: Anamorphic.squeeze(settings.desqueeze), steadiness: seen.isSteadied ? seen.steadiness : nil)
        return TakeSidecar(plan: plan, startedAt: .now, appBuild: "\(AppInfo.version) (\(AppInfo.build))",
                           phoneModel: DeviceInfo.model, iosVersion: UIDevice.current.systemVersion,
                           calibration: calibration.calibration(for: seen.stop.lens),
                           whiteBalance: .init(request: seen.whiteBalance, kelvin: seen.readout?.kelvin ?? 0,
                                               tint: seen.readout?.tint ?? 0))
    }

    private func stop(reason: String) async {
        guard phase == .running else { return }
        phase = .stopping
        status = .finishing
        await complete(await coordinator.stop(reason: reason), saysErrors: true)
    }

    /// The camera ended the take by itself, because of heat, a call or an error.
    private func cameraEnded(_ result: TakeResult) async {
        guard phase == .running, result.plan.id == runningID else { return }
        phase = .stopping
        status = .finishing
        // The camera has already said what broke.
        await complete(await coordinator.finish(result), saysErrors: false)
    }

    /// Asks the camera itself, because the snapshot at hand can be older than the take.
    private func checkIsStillRunning() async {
        let id = runningID
        var newest: CameraSnapshot?
        for await snapshot in await camera.snapshots() {
            newest = snapshot
            break
        }
        // Another take may have begun meanwhile.
        guard phase == .running, runningID == id, let newest, newest.recording == .idle else { return }
        if let ended = newest.endedTake, ended.plan.id == id {
            await cameraEnded(ended)
        } else {
            await stop(reason: "interrupted")
        }
    }

    private func complete(_ finished: TakeCoordinator.Finished?, saysErrors: Bool) async {
        endPhase()
        refresh()
        guard let finished else { return }
        let result = finished.result
        if let take = finished.take {
            library.insert(take, at: 0)
            // The finishing queue only reads files on the phone.
            if result.hasPicture, take.drive == nil { onFinished(take) }
        }
        if let problem = finished.problem {
            banner.show(problem)
        } else if finished.take?.drive != nil, !result.hasPicture, result.endReason != TakeResult.driveLost {
            banner.show("The take couldn’t be read. Its file is on the drive.")
        } else if let note = result.note, saysErrors || !result.isError || banner.message == nil
                    || result.endReason == TakeResult.driveLost {
            banner.show(note)
        }
        if result.plan.usesProStorage {
            refillingSince = .now       // already here, so that a quick next press waits for it
            Task { await self.refill() }
        }
        // It may be plugged in again already.
        if result.endReason == TakeResult.driveLost, drive.state.isUsable { Task { await recoverFromDrive() } }
    }

    private func endPhase() {
        runningPlace = nil
        runningPlan = nil
        phase = .idle
        status = .idle
        armedSince = nil
        timeLeft.reset()
        backgroundTime?.end()
        backgroundTime = nil
    }

    /// The camera stops with the app, and this gives the take's details time to reach the disk.
    func appWentToBackground() {
        guard phase != .idle, backgroundTime == nil else { return }
        backgroundTime = BackgroundTime.begin("Save take")
    }

    // MARK: What to do when recording is off

    /// Best effort: iOS gives back what the free space allows. Runs after every take, too.
    func refill() async {
        guard !isRefilling else { return }
        isRefilling = true
        refillingSince = .now
        await storage.replenish()
        refillingSince = nil
        isRefilling = false
        refresh()
    }

    /// The button beside the reason, which wants an answer when it didn't help.
    func refillByHand() async {
        await refill()
        if fixes.contains(.refill) { banner.show("iOS couldn’t refill it. The phone needs more free space.") }
    }

    func openStorageSettings() { storage.openSettings() }

    private var hevcMode: VideoMode? { videoMode?.hevcInstead(from: seen.capabilities?.videoModes ?? []) }

    /// HEVC takes go into the app's own folder and need no reserved space.
    func recordHEVC() async {
        guard phase == .idle, let hevcMode else { return }
        do { try await camera.apply(.video(hevcMode), layout: nil) } catch { banner.show(error) }
    }

    // MARK: Library

    /// At launch: completes takes of a run that crashed, and says so.
    private func openLibrary() async {
        defer { hasLoaded = true }
        await store.excludeFromBackup()
        // Takes on a drive wait for it, see `recoverFromDrive`.
        guard let unfinished = await reload()?.filter({ $0.record.drive == nil }), !unfinished.isEmpty else { return }
        let results = await coordinator.recoverAll(unfinished)
        guard !results.isEmpty else { return }
        await reload()
        // The finishing queue gets these as well.
        let recovered = Set(results.filter(\.hasPicture).map(\.plan.id))
        for take in library where take.isCleanTake && take.plan.map({ recovered.contains($0.id) }) == true { onFinished(take) }
        banner.show(Self.report(on: results), staysUntilTapped: true)
    }

    /// Looks on a drive that has just come for takes it was pulled from, or that a crash left on it.
    private func recoverFromDrive() async {
        wantsRecovery = true
        guard !isRecovering else { return }
        isRecovering = true
        defer { isRecovering = false }
        // Once more if the drive came again meanwhile.
        while wantsRecovery {
            wantsRecovery = false
            await searchDrive()
        }
    }

    private func searchDrive() async {
        // Nothing reads the folders during a take.
        while isLoading || phase != .idle { try? await Task.sleep(for: .milliseconds(200)) }
        guard let unfinished = await reload()?.filter({ $0.record.drive != nil }), !unfinished.isEmpty else { return }
        let results = await coordinator.recoverAll(unfinished)
        guard !results.isEmpty else { return }
        await reload()
        let saved = results.filter { !$0.isError }.count, lost = results.count - saved
        func takes(_ count: Int) -> String { count == 1 ? "One take" : "\(count) takes" }
        var text: [String] = []
        if saved > 0 { text.append("\(takes(saved)) on the drive recovered.") }
        if lost > 0 { text.append("\(takes(lost)) couldn’t be opened. Look in the drive’s DCIM folder.") }
        banner.show(text.joined(separator: " "), staysUntilTapped: true)
    }

    private static func report(on results: [TakeResult]) -> String {
        let saved = results.filter(\.hasPicture).count
        func takes(_ count: Int) -> String { count == 1 ? "One take" : "\(count) takes" }
        if saved == results.count { return "ProCam closed during a take. \(takes(saved)) recovered." }
        let damaged = results.filter { !$0.hasPicture && $0.bytes > 0 }.count
        let rest = damaged > 0 ? "\(takes(results.count - saved)) couldn’t be recovered. What is left is in the library."
            : "\(takes(results.count - saved)) left no file."
        return saved > 0 ? "\(takes(saved)) recovered. \(rest)" : "ProCam closed during a take. \(rest)"
    }

    /// Reads the folders again, because files also come and go through the Files app. Not during a take.
    @discardableResult
    func reload() async -> [UnfinishedTake]? {
        guard phase == .idle, !isLoading else { return nil }
        isLoading = true
        defer { isLoading = false }
        do {
            let found = try await store.scan()
            library = found.takes
            loadProblem = found.problem
            return found.unfinished
        } catch {
            Log.error(.files, "takes not listed", ["error": "\(error)"])
            loadProblem = error.localizedDescription
            return nil
        }
    }

    /// On the phone.
    var totalBytes: Int64 { library.filter { $0.drive == nil }.reduce(0) { $0 + $1.bytes } }

    func rename(_ take: LibraryTake, to title: String) async throws {
        _ = try await store.rename(take, to: title)
        await reload()
    }

    /// Keeps another look for a clean take, for the next time it is opened and for its exports.
    func setLook(_ look: Look?, of take: LibraryTake) async throws {
        try await store.setLook(look, of: take)
        guard let index = library.firstIndex(where: { $0.id == take.id }) else { return }
        library[index].plan?.look = look
        library[index].result?.plan.look = look
    }

    /// `keepsCopies` deletes only the clean take. Its details stay with the finished copies.
    func delete(_ takes: [LibraryTake], keepsCopies: Bool = false) async throws {
        do {
            try await store.delete(takes.flatMap { keepsCopies && !$0.copies.isEmpty ? [$0.movie] : $0.files })
        } catch {
            await reload()
            throw error
        }
        await reload()
    }
}
