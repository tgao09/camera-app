import CamCore
import Observation

/// Where the clip points of the zebras come from.
enum ZebraBasis: String, Sendable {
    case standard = "default"   // the built-in ones
    case measured
    case estimated              // RAW: the stripes read the small preview frames, not the sensor
}

/// One clip calibration per lens, and the run that measures them.
@MainActor @Observable final class CalibrationModel {
    enum Stage: Equatable {
        case closed
        case ready                              // explains the run and shows what is saved
        case running(Calibrator.Status)
        case finished(CalibrationRecord)        // not saved until `use`
        case failed(String)
    }

    private(set) var stage = Stage.closed
    /// The lens that the screen is about.
    private(set) var lens = Lens.wide24
    private(set) var records: [Lens: CalibrationRecord]

    @ObservationIgnored private let store: CalibrationStore
    @ObservationIgnored private var warnedIOSBuild: String?
    @ObservationIgnored private var task: Task<CalibrationRecord, any Error>?

    init(store: CalibrationStore, banner: BannerModel) {
        self.store = store
        let file = store.load()
        records = Dictionary(file.lenses.map { ($0.calibration.lens, $0) }, uniquingKeysWith: { _, last in last })
        warnedIOSBuild = file.warnedIOSBuild
        if records.values.contains(where: isOutdated), warnedIOSBuild != DeviceInfo.iosBuild {
            banner.show("iOS was updated since the zebras were calibrated. Run the calibration again.")
            warnedIOSBuild = DeviceInfo.iosBuild
            save()
        }
    }

    // MARK: What the zebras use

    var measured: [Lens: LensCalibration] { records.mapValues(\.calibration) }

    /// The measured one, or the built-in default, whose `measuredAt` is nil.
    func calibration(for lens: Lens) -> LensCalibration { records[lens]?.calibration ?? .builtIn(lens) }

    func isOutdated(_ record: CalibrationRecord) -> Bool { record.iosBuild != DeviceInfo.iosBuild }

    /// nil where no Log zebras are drawn: in photo mode, and without live frames.
    func basis(for snapshot: CameraSnapshot) -> ZebraBasis? {
        guard let mode = snapshot.mode?.video, snapshot.layout != .movieFile else { return nil }
        if !mode.usesAppleLog { return .estimated }
        return records[snapshot.stop.lens] == nil ? .standard : .measured
    }

    /// For the report: every lens, with all measured points.
    var reportEntries: [CalibrationRecord] {
        Lens.allCases.map { records[$0] ?? CalibrationRecord(calibration: .builtIn($0)) }
    }

    // MARK: The screen

    var isOpen: Bool { stage != .closed }

    func open(_ lens: Lens) {
        guard !isOpen else { return }
        self.lens = lens
        stage = .ready
    }

    /// Not while a run is on, which has to put the camera back first.
    func show(_ lens: Lens) {
        guard !isRunning else { return }
        self.lens = lens
        stage = .ready
    }

    func close() {
        if isRunning { cancel() } else { stage = .closed }
    }

    // MARK: A run

    var isRunning: Bool { if case .running = stage { true } else { false } }

    func start(on model: AppModel) {
        guard !isRunning else { return }
        let lens = lens
        task = Task { try await run(lens, on: model) }
    }

    /// For the test bench: the result comes back, and the Cancel button on the screen works as well.
    func measure(_ lens: Lens, on model: AppModel) async throws -> CalibrationRecord {
        guard !isRunning else { throw CalibrationError.alreadyRunning }
        let work = Task { try await run(lens, on: model) }
        task = work
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// The screen is back at `.ready` once the camera is as it was.
    func cancel() { task?.cancel() }

    /// Measures one lens and leaves the result on the screen. It counts only after `use`.
    func run(_ lens: Lens, on model: AppModel) async throws -> CalibrationRecord {
        guard !isRunning else { throw CalibrationError.alreadyRunning }
        guard !model.screen.isTakeRunning else { throw CalibrationError.takeRunning }
        self.lens = lens
        let calibrator = Calibrator(camera: model.environment.camera, lens: lens)
        stage = .running(calibrator.statuses.value)
        let statuses = calibrator.statuses.stream()
        let follower = Task { [weak self] in
            for await status in statuses {
                guard let self, self.isRunning, !Task.isCancelled else { return }
                self.stage = .running(status)
            }
        }
        model.addFrameConsumer(calibrator)
        defer {
            follower.cancel()
            model.removeFrameConsumer(calibrator)
            if calibrator.isCameraChanged { model.banner.show("The camera couldn’t go back to your mode. Choose mode and lens again.") }
        }
        do {
            let record = try await calibrator.run()
            stage = .finished(record)
            return record
        } catch {
            stage = error is CancellationError ? .ready : .failed(error.localizedDescription)
            throw error
        }
    }

    func use(_ record: CalibrationRecord) {
        records[record.calibration.lens] = record
        save()
        lens = record.calibration.lens
        stage = .ready
    }

    /// Back to the built-in clip points.
    func reset(_ lens: Lens) {
        records[lens] = nil
        save()
    }

    private func save() {
        store.save(CalibrationFile(lenses: Lens.allCases.compactMap { records[$0] }, warnedIOSBuild: warnedIOSBuild))
    }
}
