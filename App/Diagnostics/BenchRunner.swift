import CamCore
import Foundation
import Observation

/// What the tests of the bench replace.
struct BenchTools: Sendable {
    /// Every measuring time is multiplied by this.
    var pace = 1.0
    /// The clip point of one lens, which needs a person with a lamp.
    var calibrate: @MainActor @Sendable (Lens, AppModel) async throws -> CalibrationRecord = { lens, model in
        try await model.calibration.measure(lens, on: model)
    }
}

/// The guided test: what is on its screen, one check after the other, and what the results change in the app.
@MainActor @Observable final class BenchRunner {
    enum Stage: Equatable {
        case closed
        case intro
        case ready(Int)         // explains the check with this ID and waits for Start
        case running(Int)
        case finished
    }

    struct Question: Equatable, Identifiable {
        let id = UUID()
        var text: String
        var options: [String]
    }

    /// Something that should be fixed before the test. The person may go on anyway.
    struct Warning: Equatable, Identifiable {
        var id: String          // also its name in the report
        var text: String
        var isStorage = false   // offers the way to the settings
    }

    private(set) var stage = Stage.closed
    private(set) var file: BenchFile
    private(set) var warnings: [Warning] = []
    /// What is going on right now, such as "Recording. 12 seconds left."
    private(set) var line = ""
    private(set) var question: Question?
    private(set) var runBegan = Date.now
    /// True from Skip until the camera is ready for the next check.
    private(set) var isEnding = false
    /// Skip was tapped long ago, and the check still hasn't ended.
    private(set) var isStuck = false
    /// The result of the check before the one on the screen.
    private(set) var last: BenchCheckResult?
    private var isPutOff = false
    /// The checks that run again, in order. Empty = the whole list, from the first one without a result.
    private var repeats: [Int] = []

    @ObservationIgnored var tools = BenchTools()
    @ObservationIgnored private let environment: AppEnvironment
    @ObservationIgnored private let settings: SettingsModel
    @ObservationIgnored private let report: ReportStore
    @ObservationIgnored private let store: BenchStore
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var answer: String?
    @ObservationIgnored private(set) var hasLeftApp = false
    @ObservationIgnored private(set) var isInFront = true
    /// The camera as it was before the test.
    @ObservationIgnored private var before: CameraSnapshot?
    @ObservationIgnored private var ownLogBefore: OwnLogOffer?

    init(environment: AppEnvironment, settings: SettingsModel, report: ReportStore) {
        self.environment = environment
        self.settings = settings
        self.report = report
        store = BenchStore(folders: environment.folders)
        file = store.load() ?? BenchFile()
        if let id = file.running, let check = Self.check(id) {
            // Exactly what the bench is there to find.
            Log.error(.bench, "the app closed during a check", ["check": id])
            file.put(BenchCheckResult(id: id, name: check.name, status: .failed, errors: ["The app closed during this check."]))
            file.running = nil
            deleteUnfinishedTake()
            let content = file
            Task { [store] in await store.save(content) }
        }
        publish()
    }

    /// Before the take list looks for takes that a crash has cut off, because nobody made this one on purpose.
    private func deleteUnfinishedTake() {
        guard let paths = file.unfinishedTake else { return }
        file.unfinishedTake = nil
        do {
            let folder = try environment.folders.allTakes()
            for path in paths {
                let url = folder.appending(path: path, directoryHint: .notDirectory)
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            }
        } catch { Log.error(.bench, "test take not deleted", ["error": "\(error)"]) }
    }

    /// Saved before the recorder starts. nil once the take is closed.
    func noteUnfinishedTake(_ files: [URL]?) async {
        file.unfinishedTake = files?.map { "\($0.deletingLastPathComponent().lastPathComponent)/\($0.lastPathComponent)" }
        await store.save(file)
    }

    static func check(_ id: Int) -> (any BenchCheck)? { BenchChecks.all.first { $0.id == id } }

    // MARK: What the screens ask

    var isOpen: Bool { stage != .closed }
    var isRunning: Bool { if case .running = stage { true } else { false } }

    /// The card on the main screen, until the test has run once on this version of iOS. Never on a pretend camera.
    var isOffered: Bool {
        !isOpen && !isPutOff && environment.fakeParts.isEmpty && settings.benchIOSBuild != DeviceInfo.iosBuild
    }
    func putOff() { isPutOff = true }

    var hasBegun: Bool { file.startedAt != nil && file.finishedAt == nil }
    /// The first check without a result.
    var nextID: Int? { repeats.first ?? BenchChecks.all.first { file.result(of: $0.id) == nil }?.id }
    /// The checks worth running again after a new version of the app.
    var openIDs: [Int] { BenchChecks.all.map(\.id).filter { file.result(of: $0).map { $0.status != .passed } ?? false } }

    func count(_ status: BenchCheckResult.Status) -> Int {
        file.checks.count { $0.id > 0 && $0.status == status }
    }

    // MARK: Buttons

    func open(on model: AppModel) {
        guard !isOpen, !model.screen.isTakeRunning, !model.calibration.isOpen else { return }
        model.screen.sheet = nil
        model.screen.panel = nil
        model.screen.isDrawerOpen = false
        model.screen.focus.clear()
        before = model.camera.snapshot
        ownLogBefore = settings.values.ownLogOffer
        last = nil
        stage = .intro
        holdOtherWork(true, on: model)
        lookAtPhone(model)
    }

    /// Battery, space and storage. Called again when the person comes back from fixing something.
    func lookAtPhone(_ model: AppModel) {
        let device = DeviceInfo.current()
        var found: [Warning] = []
        if let battery = device.battery, battery < 0.4 {
            found.append(Warning(id: "battery", text: "The battery is at \(Int((battery * 100).rounded()))%. Charge it to 40% first. Unplug it for the test, because charging warms the phone."))
        }
        if device.lowPower {
            found.append(Warning(id: "lowPower", text: "Low Power Mode is on and slows the phone down. Turn it off in Settings, Battery."))
        }
        if let free = environment.takeTools.freeBytes(), free < 15_000_000_000 {
            found.append(Warning(id: "space", text: "Only \(free / 1_000_000_000) GB are free, and the test needs 15. Delete something large."))
        }
        switch environment.proStorage.state.status {
        case .ready, .busy: break
        case .notConfigured:
            found.append(Warning(id: "storage", text: "Pro Video Storage isn’t set up. That is space the phone keeps free for large videos. Reserve at least 20 GB.",
                                 isStorage: true))
        case .unsupported: found.append(Warning(id: "storage", text: "iOS offers this app no Pro Video Storage, so four recordings are left out."))
        case .error: found.append(Warning(id: "storage", text: "Pro Video Storage can’t be read. Restart the phone."))
        }
        if model.camera.snapshot.thermal != .nominal, model.camera.snapshot.thermal != .fair {
            found.append(Warning(id: "heat", text: "The phone is hot. Let it cool down first."))
        }
        if warnings != found { warnings = found }
    }

    func openStorageSettings() { environment.proStorage.openSettings() }

    var keepsClips: Bool {
        get { file.keepsClips }
        set {
            file.keepsClips = newValue
            save()
        }
    }

    /// Starts the list, or goes on where it was left.
    func begin() {
        guard stage == .intro else { return }
        if !hasBegun {
            let keepsClips = file.keepsClips
            file = BenchFile(startedAt: .now, keepsClips: keepsClips)
        }
        // Number 0 is the look at the phone itself.
        noteWarnings()
        save()
        goOn()
    }

    /// Only the checks that didn't pass. The other results stay, so the report is complete again afterwards.
    func beginAgain() {
        guard stage == .intro || stage == .finished, !openIDs.isEmpty else { return }
        repeats = openIDs
        last = nil
        noteWarnings()
        save()
        goOn()
    }

    private func noteWarnings() {
        file.put(BenchCheckResult(id: 0, name: "Before the test", status: warnings.isEmpty ? .passed : .unsure,
                                  values: Dictionary(uniqueKeysWithValues: warnings.map { ($0.id, .text("not ready")) }),
                                  errors: warnings.map(\.text)))
    }

    func startOver() {
        guard stage == .intro || stage == .finished else { return }
        file = BenchFile(keepsClips: file.keepsClips)
        last = nil
        repeats = []
        stage = .intro
        save()
    }

    func start(on model: AppModel) {
        guard case .ready(let id) = stage, let check = Self.check(id) else { return }
        run(check, on: model)
    }

    /// The last check once more, because something disturbed it.
    func repeatLast(on model: AppModel) {
        guard !isRunning, let last, let check = Self.check(last.id) else { return }
        run(check, on: model)
    }

    /// Leaves out the check on the screen, or ends the one that is running.
    func skip() {
        switch stage {
        case .ready(let id):
            guard let check = Self.check(id) else { return }
            if repeats.contains(id), let old = file.result(of: id) { return finish(old) }       // better than "skipped"
            finish(BenchCheckResult(id: id, name: check.name, status: .skipped, errors: ["Skipped by hand."]))
        case .running:
            isEnding = true
            task?.cancel()
            watchEnding()
        case .closed, .intro, .finished:
            break
        }
    }

    /// iOS sometimes never answers. The camera can't be used again then, and only a new start of the app helps.
    private func watchEnding() {
        let began = runBegan, step = line
        Task {
            try? await Task.sleep(for: .seconds(30))
            guard isEnding, runBegan == began else { return }
            isStuck = true
            Log.error(.bench, "check doesn't end", ["step": step])
        }
    }

    func reply(_ option: String) { answer = option }

    /// The results stay, and the test goes on later where it was left.
    func close(on model: AppModel) {
        guard !isRunning, isOpen else { return }
        stage = .closed
        repeats = []
        holdOtherWork(false, on: model)
        guard let before else { return }
        self.before = nil
        Task {
            let bench = BenchContext(check: 0, model: model, runner: self)
            // The camera keeps the mode it has, so a layout that was switched off would stay until the next change, and
            // so would the list of modes with or without our own Log.
            await bench.restore(before, setsUpAgain: settings.values.ownLogOffer != ownLogBefore || settings.layouts.contains { !$0.works })
        }
    }

    /// Finished copies and photos would spoil the speed values.
    private func holdOtherWork(_ holds: Bool, on model: AppModel) {
        model.finish.waitsForTest = holds
        model.photoFinisher.testChanged(isOpen: holds)
    }

    func appWentToBackground() {
        hasLeftApp = true
        isInFront = false
    }
    func appBecameActive() { isInFront = true }

    // MARK: The live picture

    func rememberView(of model: AppModel) async {
        file.view = BenchView(lookID: model.looks.videoLook?.id, showsZebras: model.scopes.showsZebras,
                              showsHistogram: model.scopes.showsHistogram, showsFalseColour: model.scopes.showsFalseColour)
        await store.save(file)
    }

    /// After the check that changed it, or at launch when the app closed during that check.
    func putBackView(on model: AppModel) {
        guard let view = file.view else { return }
        file.view = nil
        model.looks.videoLook = model.looks.looks.first { $0.id == view.lookID }
        settings.videoLookID = view.lookID      // at launch, the film looks come a moment later and look here
        model.scopes.showsZebras = view.showsZebras
        model.scopes.showsHistogram = view.showsHistogram
        model.scopes.showsFalseColour = view.showsFalseColour
        save()
    }

    // MARK: One check

    private func run(_ check: any BenchCheck, on model: AppModel) {
        stage = .running(check.id)
        line = "Getting the camera ready."
        last = nil
        runBegan = .now
        isEnding = false
        isStuck = false
        hasLeftApp = false
        let old = file.result(of: check.id).map { result in
            (result: result, takes: file.takes.filter { $0.check == check.id }, trials: file.trials.filter { $0.check == check.id })
        }
        file.forget(check.id)
        file.running = check.id
        task = Task {
            await store.save(file)
            let bench = BenchContext(check: check.id, model: model, runner: self)
            var result = await check.run(bench)
            line = "Getting ready for the next step."
            await bench.tidy()
            if hasLeftApp, !check.expectsLeaving, result.status == .failed || result.status == .passed {
                result.status = .unsure
                result.errors.append("The app was left during this check.")
            }
            if isEnding, result.status == .skipped, let old {      // better than "skipped"
                file.forget(check.id)
                file.takes += old.takes
                file.trials += old.trials
                result = old.result
            }
            file.running = nil
            question = nil
            isEnding = false
            isStuck = false
            finish(result)
        }
    }

    private func finish(_ result: BenchCheckResult) {
        file.put(result)
        last = result
        repeats.removeAll { $0 == result.id }
        save()
        goOn()
    }

    private func goOn() {
        if let nextID {
            stage = .ready(nextID)
        } else {
            stage = .finished
            file.finishedAt = .now
            useResults()
            save()
        }
    }

    // MARK: For the checks

    func say(_ text: String) { line = text }

    func note(_ take: BenchTake, trial: LayoutTrial?) {
        file.takes.append(take)
        if let trial { file.trials.append(trial) }
        save()
    }

    func note(_ trial: LayoutTrial) { file.trials.append(trial) }

    /// What the app will use for this mode, as far as the test knows by now.
    func bestLayout(for mode: VideoMode) -> CaptureLayout {
        let off = LayoutVerdict.list(file.trials).filter { $0.mode == mode && !$0.works }.map(\.layout)
        return LayoutChoice.order(for: .video(mode)).first { !off.contains($0.rawValue) } ?? .singleStream
    }

    /// Waits for a tap on one of `options`. Skip ends the wait.
    func ask(_ text: String, _ options: [String]) async throws -> String {
        answer = nil
        question = Question(text: text, options: options)
        defer { question = nil }
        while true {
            if let answer { return answer }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    // MARK: Results

    private func save() {
        publish()
        let content = file
        Task { [store] in await store.save(content) }
    }

    private func publish() {
        report.set(.checks, file.checks)
        report.set(.takes, file.takes)
    }

    /// What the app does differently from now on. Clip points and data rates were saved when they were measured.
    private func useResults() {
        let build = DeviceInfo.iosBuild
        let verdicts = LayoutVerdict.list(file.trials)
        let engine = file.result(of: FilmEngineCheck.id)?.values[FilmEngineCheck.verdict]?.text
        let ownLog = OwnLogRecord(checks: file.checks, iosBuild: build)
        settings.change { settings in
            for verdict in verdicts {
                guard let layout = CaptureLayout(rawValue: verdict.layout) else { continue }
                settings.remember(layout, for: verdict.mode, iosBuild: DeviceInfo.layoutKey, works: verdict.works)
            }
            if let engine { settings.usesFilmEngineLive = engine == "yes" }
            settings.benchIOSBuild = build
            settings.ownLog = ownLog
        }
        Log.info(.bench, "bench finished", [
            "layouts": verdicts.map { "\($0.mode.settingsKey) \($0.layout) \($0.works)" }.joined(separator: ", "),
            "filmEngineLive": engine ?? "not measured", "ownLog": "\(ownLog.offer)",
        ])
    }
}
