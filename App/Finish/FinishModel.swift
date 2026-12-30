import CamCore
import Foundation
import Observation

/// The queue of finished copies and its progress. It makes one copy at a time while the app is open, and steps back for
/// takes, photos and heat.
@MainActor @Observable final class FinishModel {
    /// Why the queue waits although the app is open.
    enum Hold: Equatable {
        case test, take, photos, heat

        var text: String {
            switch self {
            case .test: "Waits for the phone test"
            case .take: "Waits for the take"
            case .photos: "Waits for your photos"
            case .heat: "Waits until the phone is cooler"
            }
        }
    }

    private(set) var queue: FinishQueue
    /// The copy that is being made, also while it waits.
    private(set) var runningID: UUID?
    private(set) var progress: FinishProgress?
    /// Photo developing goes first.
    private var photosAreWaiting: Bool

    private var phoneIsHot: Bool
    /// The phone test measures how fast the phone is, so nothing else may work meanwhile.
    var waitsForTest = false
    private var isInFront = false

    /// The export that is on its way into Photos, and why the last tries failed.
    private(set) var savingID: UUID?
    private(set) var saveProblems: [UUID: PhotosProblem] = [:]

    @ObservationIgnored private var gate: FinishGate?
    @ObservationIgnored private var worker: Task<Void, Never>?
    /// Set while a file is being made.
    @ObservationIgnored private var workingID: UUID?
    /// Whether `starts` of that job counts this run.
    @ObservationIgnored private var isCounted = false
    @ObservationIgnored private var hasRemovedPartials = false
    @ObservationIgnored private var backgroundTime: BackgroundTime?
    @ObservationIgnored private var heatObserver: (any NSObjectProtocol)?

    @ObservationIgnored private let store: FinishStore
    @ObservationIgnored private let luts: LUTFiles
    @ObservationIgnored private let freeBytes: @Sendable () -> Int64?
    @ObservationIgnored private let settings: SettingsModel
    @ObservationIgnored private let camera: CameraModel
    @ObservationIgnored private let takes: TakesModel
    @ObservationIgnored private let banner: BannerModel
    @ObservationIgnored private let saveToPhotos: @Sendable (URL) async throws -> Void

    init(environment: AppEnvironment, settings: SettingsModel, camera: CameraModel, takes: TakesModel,
         photosAreBusy: Broadcaster<Bool>, banner: BannerModel,
         saveToPhotos: @escaping @Sendable (URL) async throws -> Void = PhotosSaver.save) {
        self.saveToPhotos = saveToPhotos
        store = FinishStore(folders: environment.folders)
        luts = LUTFiles(folders: environment.folders)
        freeBytes = environment.takeTools.freeBytes
        self.settings = settings
        self.camera = camera
        self.takes = takes
        self.banner = banner
        queue = store.load()
        photosAreWaiting = photosAreBusy.value
        phoneIsHot = ThermalLevel(ProcessInfo.processInfo.thermalState).stopsDeveloping
        followHeat()
        Task { [weak self] in
            for await isBusy in photosAreBusy.stream() {
                guard let self else { return }
                if self.photosAreWaiting != isBusy { self.photosAreWaiting = isBusy }
            }
        }
        followConditions()
    }

    isolated deinit {
        heatObserver.map(NotificationCenter.default.removeObserver)
        gate?.cancel()
    }

    // MARK: Adding

    /// Called after every take that has a picture, and at launch for takes recovered after a crash.
    func takeFinished(_ take: LibraryTake) {
        guard settings.makesFinishedCopies, let look = take.plan?.look, reasonAgainst(take) == nil else { return }
        add(take, look: look, preset: settings.finishPreset, crops: settings.cropsFinishedCopies)
    }

    /// Why this take can't have a finished copy, in plain words. nil = it can.
    func reasonAgainst(_ take: LibraryTake) -> String? {
        guard take.drive == nil else { return "This take is on a drive. Only takes on the phone can be exported here." }
        guard take.isCleanTake else { return "The original take was deleted, and an export can only be made from it." }
        guard let plan = take.plan else { return "The details of this take are missing, so its colors are unknown." }
        if plan.bakesLook { return "This take was recorded with its look in the file, so there is no Log picture left to export." }
        if plan.mode.isRAW, settings.rawUnreadableIOSBuild == DeviceInfo.iosBuild { return FinishError.rawNotReadable.localizedDescription }
        return nil
    }

    func add(_ take: LibraryTake, look: Look, preset: FinishPreset, crops: Bool) {
        add(take, look: look, preset: preset, framing: crops ? take.plan?.framing ?? .none : .none)
    }

    func add(_ take: LibraryTake, look: Look, preset: FinishPreset, framing: FramingGuide, holdsStill: Bool = false,
             straighten: Double = 0) {
        guard let plan = take.plan else { return }
        // Small enough that counting frames up from it never overflows.
        let seed = UInt32.random(in: 0..<1_000_000_000)
        change {
            $0.add(FinishJob(takeID: plan.id, look: look, preset: preset, framing: framing, seed: seed,
                             holdsStill: holdsStill ? true : nil, straighten: straighten > 0 ? straighten : nil))
        }
        work()
    }

    // MARK: The queue

    func remove(_ job: FinishJob) {
        change { $0.remove(job.id) }
        if runningID == job.id { gate?.cancel() }
    }

    func tryAgain(_ job: FinishJob) {
        change { $0.tryAgain(job.id) }
        work()
    }

    // MARK: Done

    /// A finished export as the library knows it. nil = it was deleted, or the library isn't read yet.
    func movie(of export: FinishedExport) -> LibraryTake? {
        func isIt(_ file: URL) -> Bool {
            file.lastPathComponent == export.fileName && file.deletingLastPathComponent().lastPathComponent == export.folder
        }
        for take in takes.library where take.drive == nil {
            if !take.isCleanTake, isIt(take.movie) { return take }
            if let copy = take.finishedCopies.first(where: { isIt($0.movie) }) { return copy }
        }
        return nil
    }

    /// Those whose file is still there.
    var done: [FinishedExport] { queue.done.filter { movie(of: $0) != nil } }

    /// Takes it off the list. The file stays in the library.
    func dismiss(_ export: FinishedExport) {
        saveProblems[export.id] = nil
        change { $0.removeDone(export.id) }
    }

    func addToPhotos(_ export: FinishedExport) async {
        guard savingID == nil, let movie = movie(of: export)?.movie else { return }
        savingID = export.id
        saveProblems[export.id] = nil
        defer { savingID = nil }
        do {
            try await saveToPhotos(movie)
            change { $0.savedToPhotos(export.id) }
        } catch {
            saveProblems[export.id] = error as? PhotosProblem ?? .refused(error.localizedDescription)
            Log.error(.finish, "export not added to Photos", ["error": "\(error)"])
        }
    }

    /// The take a job belongs to. nil = it was deleted, or the library isn't read yet.
    func take(of job: FinishJob) -> LibraryTake? {
        takes.library.first { $0.isCleanTake && $0.plan?.id == job.takeID }
    }

    /// One short line about a job.
    func text(for job: FinishJob) -> String {
        if let problem = job.problem { return problem }
        if job.id == runningID, let progress { return hold?.text ?? progress.text }
        return job.id == queue.next?.id ? hold?.text ?? "Starting" : "Next in line"
    }

    /// For the drawer: "42%" or "2". nil = there is nothing to do.
    var shortText: String? {
        guard !queue.jobs.isEmpty else { return nil }
        if let progress, runningID != nil, queue.jobs.count == 1 { return "\(Int(progress.fraction * 100))%" }
        return "\(queue.jobs.count)"
    }

    private func change(_ change: (inout FinishQueue) -> Void) {
        change(&queue)
        store.save(queue)
    }

    // MARK: When it may work

    var hold: Hold? {
        if waitsForTest { return .test }
        switch takes.status {
        case .arming, .recording, .finishing: return .take
        case .idle, .failed: break
        }
        if photosAreWaiting { return .photos }
        // Without a running camera its last value is old.
        let cameraIsHot = camera.snapshot.phase == .running && camera.snapshot.thermal.stopsDeveloping
        return cameraIsHot || phoneIsHot ? .heat : nil
    }

    func appBecameActive() {
        isInFront = true
        work()
    }

    /// iOS allows no GPU work in the background, so the copy stops and starts again later.
    func appWentToBackground() {
        isInFront = false
        guard let gate else { return }
        gate.cancel()
        if backgroundTime == nil { backgroundTime = BackgroundTime.begin("Stop finished copy") }
    }

    private func followHeat() {
        heatObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil) { [weak self] _ in
            // It arrives on any thread.
            Task { @MainActor [weak self] in self?.phoneIsHot = ThermalLevel(ProcessInfo.processInfo.thermalState).stopsDeveloping }
        }
    }

    /// Holds or frees the running copy after every change of what `hold` is made from.
    private func followConditions() {
        let (hold, _) = withObservationTracking { (hold, takes.hasLoaded) } onChange: { [weak self] in
            // Called just before the change, so the new value is read one step later.
            Task { @MainActor [weak self] in self?.followConditions() }
        }
        gate?.set(paused: hold != nil)
        countStart()
        work()
    }

    // MARK: Working

    /// Starts the next copy, if nothing speaks against it and none is running.
    private func work() {
        guard worker == nil, canStart else { return }
        worker = Task { [weak self] in
            // Asked anew each time without a wait in between, so that no change is missed.
            while let job = self?.nextJob() { await self?.make(job) }
        }
    }

    /// A copy that waits isn't to blame if the app ends, so only a working one counts as started.
    private func countStart() {
        guard let workingID, isCounted != (hold == nil) else { return }
        isCounted.toggle()
        change { if isCounted { $0.started(workingID) } else { $0.held(workingID) } }
    }

    private var canStart: Bool { isInFront && hold == nil && takes.hasLoaded && queue.next != nil }

    private func nextJob() -> FinishJob? {
        guard canStart, let job = queue.next else {
            worker = nil
            return nil
        }
        return job
    }

    private func make(_ job: FinishJob) async {
        let gate = FinishGate(isPaused: hold != nil)
        self.gate = gate
        runningID = job.id
        defer {
            self.gate = nil
            runningID = nil
            workingID = nil
            isCounted = false
            progress = nil
            backgroundTime?.end()
            backgroundTime = nil
        }
        if !hasRemovedPartials {
            await store.removePartials()
            hasRemovedPartials = true
        }
        guard let take = await findTake(of: job) else { return }
        guard !gate.isCancelled, queue.contains(job.id), let plan = take.plan else { return }
        workingID = job.id
        countStart()
        await store.flush()

        let partial = FinishStore.partial(of: job, beside: take.movie)
        do {
            // The name on the disk counts. iOS names files on a drive by itself, and then the plan knows better.
            guard let name = TakeName(fileName: take.movie.lastPathComponent) ?? TakeName(fileName: plan.fileName) else {
                throw FinishError.noName
            }
            let order = FinishOrder(job: job, movie: take.movie, plan: plan, partial: partial, luts: luts,
                                    usualPixelsPerSecond: queue.pixelsPerSecond, freeBytes: freeBytes)
            let done = try await FinishWork.make(order, gate: gate) { [weak self] progress in
                Task { @MainActor [weak self] in self?.show(progress, of: job.id) }
            }
            // Removed or deleted in the last moment.
            guard queue.contains(job.id), self.take(of: job) != nil || hasUnreadableTake else {
                await store.remove(partial)
                change { $0.remove(job.id) }
                return
            }
            let file = try await store.publish(partial, look: job.look, take: name)
            let export = FinishedExport(id: job.id, folder: file.deletingLastPathComponent().lastPathComponent,
                                        fileName: file.lastPathComponent, title: "\(take.title) · \(job.look.name)",
                                        note: done.steadyProblem)
            change { $0.finished(job.id, pixelsPerSecond: done.ownPixelsPerSecond, export: export) }
            // The library shows it too, but it may be closed.
            banner.show(done.steadyProblem == nil ? "Export finished. It’s in the library, not in Photos."
                : "Export finished, but it doesn’t hold still. The library says why.")
            Log.info(.finish, "copy finished", ["frames": done.frames, "seconds": done.workedSeconds,
                                                "bytes": TakeRules.fileBytes(file), "preset": job.preset.rawValue])
            // One that has already begun may have read the folder too early.
            while takes.isLoading { try? await Task.sleep(for: .milliseconds(50)) }
            await takes.reload()        // does nothing during a take, and the library reads the folder again when it opens
        } catch {
            await store.remove(partial)
            failed(job, plan: plan, error: error)
        }
        // While there still is background time.
        await store.flush()
    }

    private func failed(_ job: FinishJob, plan: TakePlan, error: any Error) {
        guard let now = queue.jobs.first(where: { $0.id == job.id }) else { return }       // removed by hand
        switch error as? FinishError {
        case .cancelled:
            change { $0.interrupted(job.id) }
            Log.info(.finish, "copy stopped, it starts again later")
            return
        // `starts` keeps counting, so this comes to an end.
        case .interrupted where now.starts < FinishQueue.startLimit:
            Log.warning(.finish, "copy interrupted by iOS")
            return
        case .rawNotReadable:
            // Asked once for each version of iOS.
            settings.rawUnreadableIOSBuild = DeviceInfo.iosBuild
            change { $0.remove(job.id) }
        default:
            change { $0.failed(job.id, problem: error.localizedDescription) }
        }
        Log.error(.finish, "copy failed", ["look": job.look.id, "mode": plan.mode.settingsKey, "error": "\(error)"])
        banner.show("No export of \(TakeName(fileName: plan.fileName)?.stem ?? plan.fileName). \(error.localizedDescription)")
    }

    /// nil: the job is gone from the queue, because its take is.
    private func findTake(of job: FinishJob) async -> LibraryTake? {
        if let take = take(of: job) { return take }
        // It may have come back through the Files app.
        while takes.isLoading { try? await Task.sleep(for: .milliseconds(50)) }
        await takes.reload()
        if let take = take(of: job) { return take }
        if let problem = takes.loadProblem {
            change { $0.failed(job.id, problem: problem) }
        } else if hasUnreadableTake {
            change { $0.failed(job.id, problem: "The take wasn’t found. The details of a take in the library can’t be read.") }
        } else if hold == nil {     // during a take nothing was read
            Log.info(.finish, "job dropped, its take is gone", ["look": job.look.id])
            change { $0.remove(job.id) }
        }
        return nil
    }

    /// Without its details nobody knows which take it is, so none counts as deleted.
    private var hasUnreadableTake: Bool { takes.library.contains { $0.isCleanTake && $0.plan == nil } }

    /// Reports come through tasks, which may overtake each other.
    private func show(_ progress: FinishProgress, of id: UUID) {
        guard runningID == id else { return }
        if let old = self.progress {
            // The first reading of a steady export counts to the end, and then the export starts at 0.
            guard old.isMeasuring || !progress.isMeasuring else { return }
            guard old.isMeasuring != progress.isMeasuring || progress.frames >= old.frames else { return }
        }
        self.progress = progress
    }
}
