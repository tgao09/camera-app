@preconcurrency import AVFoundation
import CamCore
import Foundation
import Observation

/// What the person did on the Camera Control button.
enum CameraButtonAction: Sendable, Equatable {
    case lens(FocalStop)
    case iris(Double)
    case shutter(seconds: Double)
    case iso(Double)
    case focus(Double)
    case look(id: String?)              // nil = the normal view
    /// The system's overlay came or went.
    case covers(Bool)
}

/// The looks the button offers after *None*.
struct CameraButtonLooks: Sendable, Equatable {
    struct Item: Sendable, Equatable {
        var id: String
        var name: String
    }
    var items: [Item] = []
    var activeID: String?
}

/// A camera whose session carries the controls. The fake camera has no session, so it has no button either.
protocol CameraButtonHosting: Actor {
    /// For one listener. The button follows the camera from the first call on.
    func buttonActions() -> AsyncStream<CameraButtonAction>
    func show(looks: CameraButtonLooks)
}

/// The controls for one lens and mode, in the order they are added: iOS may allow fewer, and then the last ones go.
struct CameraButtonPlan: Equatable {
    enum Kind: CaseIterable { case lens, iris, shutter, iso, focus, look }
    /// Equal ones can stay on the session, even when the values behind the labels have changed.
    struct Control: Equatable {
        var kind: Kind
        var labels: [String]            // none = a slider from 0 to 1
    }

    let stops: [FocalStop]
    let looks: [CameraButtonLooks.Item]
    private let iris: DialScale
    private let shutter: DialScale
    private let iso: DialScale
    private let canFocus: Bool

    init(lenses: Set<Lens>, mode: CaptureMode, capabilities: LensCapabilities, looks: [CameraButtonLooks.Item]) {
        stops = FocalStop.allCases.filter { lenses.contains($0.lens) && ($0.zoomFactor == 1 || mode.allowsCropStops) }
        self.looks = looks
        iris = .iris(capabilities)
        shutter = .shutter(capabilities, mode: mode)
        iso = .iso(capabilities)
        canFocus = capabilities.supportsManualFocus
    }

    var controls: [Control] {
        Kind.allCases.compactMap { kind in
            let labels = switch kind {
            case .lens: stops.map { "\($0.rawValue) mm" }
            case .iris: iris.entries.map(\.label)
            case .shutter: shutter.entries.map(\.label)
            case .iso: iso.entries.map(\.label)
            case .focus: [String]()
            case .look: ["None"] + looks.map(\.name)
            }
            return labels.isEmpty && kind != .focus ? nil : Control(kind: kind, labels: labels)
        }
    }

    /// `position` is an index, or the value of the slider. nil for an index that doesn't exist.
    func action(_ kind: Kind, at position: Double) -> CameraButtonAction? {
        if kind == .focus { return .focus(min(1, max(0, position))) }
        let index = Int(position)
        func value(_ scale: DialScale) -> Double? {
            scale.entries.indices.contains(index) ? scale.entries[index].value : nil
        }
        switch kind {
        case .lens: return stops.indices.contains(index) ? .lens(stops[index]) : nil
        case .iris: return value(iris).map { .iris($0) }
        case .shutter: return value(shutter).map { .shutter(seconds: $0) }
        case .iso: return value(iso).map { .iso($0) }
        case .look:
            if index == 0 { return .look(id: nil) }
            return looks.indices.contains(index - 1) ? .look(id: looks[index - 1].id) : nil
        case .focus: return nil
        }
    }

    /// Where the control stands for what the camera does now. nil = nothing to show yet.
    func position(_ kind: Kind, in snapshot: CameraSnapshot, activeLook: String?) -> Double? {
        let request = snapshot.exposure, readout = snapshot.readout
        func index(_ scale: DialScale, _ value: Double?) -> Double? { value.map { Double(scale.nearestIndex(to: $0)) } }
        switch kind {
        case .lens: return stops.firstIndex(of: snapshot.stop).map(Double.init)
        case .iris: return index(iris, request.aperture.manualValue ?? readout?.aperture)
        case .shutter: return index(shutter, request.shutterSeconds.manualValue ?? readout?.shutterSeconds)
        case .iso: return index(iso, request.iso.manualValue ?? readout?.iso)
        case .focus:
            if case .manual(let position) = snapshot.focus { return position }
            return readout?.lensPosition
        case .look:
            guard let activeLook else { return 0 }
            return looks.firstIndex { $0.id == activeLook }.map { Double($0 + 1) }
        }
    }

    /// True while the camera itself moves this value.
    func isAuto(_ kind: Kind, in snapshot: CameraSnapshot) -> Bool {
        switch kind {
        case .iris: snapshot.exposure.aperture == .auto
        case .shutter: snapshot.exposure.shutterSeconds == .auto
        case .iso: snapshot.exposure.iso == .auto
        case .focus: if case .manual = snapshot.focus { false } else { true }
        case .lens, .look: false
        }
    }

    func canMove(_ kind: Kind, in snapshot: CameraSnapshot) -> Bool {
        switch kind {
        case .lens:
            let isRecording = snapshot.recording.isTakeRunning
            return stops.contains { stop in
                stop != snapshot.stop
                    && lensBlockReason(stop, current: snapshot.stop, mode: snapshot.mode, isRecording: isRecording) == nil
            }
        case .iris: return iris.entries.count > 1       // a fixed iris has one entry
        case .shutter: return shutter.entries.count > 1
        case .iso: return iso.entries.count > 1
        case .focus: return canFocus
        case .look: return !looks.isEmpty && snapshot.layout != .movieFile     // no frames, no looks
        }
    }
}

private extension CameraButtonPlan.Kind {
    var title: String {
        switch self {
        case .lens: "Lens"
        case .iris: "Iris"
        case .shutter: "Shutter"
        case .iso: "ISO"
        case .focus: "Focus"
        case .look: "Look"
        }
    }

    /// Only SF Symbols are allowed here.
    var symbol: String {
        switch self {
        case .lens: "plus.magnifyingglass"
        case .iris: "camera.aperture"
        case .shutter: "timer"
        case .iso: "sun.max"
        case .focus: "scope"
        case .look: "camera.filters"
        }
    }
}

private extension RecorderStatus {
    var isTakeRunning: Bool {
        switch self {
        case .arming, .recording, .finishing: true
        case .idle, .failed: false
        }
    }
}

/// Keeps the controls on the session. `@unchecked Sendable`: everything in here runs on the camera's queue. The engine
/// calls it from there, and iOS delivers the delegate calls and the actions there.
final class CameraControlPanel: NSObject, AVCaptureSessionControlsDelegate, @unchecked Sendable {
    private struct Entry {
        let id: Int
        let control: CameraButtonPlan.Control
        let object: AVCaptureControl
        /// Set by us or by the person, whoever was last. An action with the same value is only our own echo.
        var shown: Double
        /// Has to be compared with the camera once more, also while the overlay is up.
        var isStale = true
        /// After a move, so that a value still on its way to the camera doesn't pull the control back.
        var heldUntil: ContinuousClock.Instant?
    }

    private static let holdTime = 1.0
    /// How long the exposure of a new lens takes to find its place.
    private static let settleTime = 1.0

    let actions: AsyncStream<CameraButtonAction>
    private let send: AsyncStream<CameraButtonAction>.Continuation
    private let queue: DispatchSerialQueue
    private var entries: [Entry] = []
    private var lastID = 0
    private var plan: CameraButtonPlan?
    private var lenses: Set<Lens> = []
    private var looks = CameraButtonLooks()
    private var snapshot = CameraSnapshot()
    /// The last reading of the lens before. Until another one comes, nothing is known about the new lens.
    private var oldReadout: CameraReadout?
    private var settlesUntil: ContinuousClock.Instant?
    private var isActive = false
    private var isCovering = false
    private var isCheckPlanned = false

    init(queue: DispatchSerialQueue) {
        self.queue = queue
        (actions, send) = AsyncStream.makeStream(of: CameraButtonAction.self)
    }

    // MARK: From the engine

    /// For a new lens or mode. Call it between `beginConfiguration` and `commitConfiguration`. A phone that refuses
    /// the button still films, so nothing in here can fail the setup.
    func configure(_ session: AVCaptureSession, for snapshot: CameraSnapshot, lenses: Set<Lens>) {
        self.lenses = lenses
        self.snapshot = snapshot
        oldReadout = snapshot.readout
        settlesUntil = nil
        guard session.supportsControls, let plan = newPlan() else { return }
        connect(plan, to: session)
    }

    /// After every change of the camera.
    func follow(_ snapshot: CameraSnapshot, on session: AVCaptureSession, isConfigured: Bool) {
        self.snapshot = snapshot
        switch snapshot.phase {
        case .starting, .running: break
        case .idle, .needsPermission, .interrupted, .failed:
            // iOS may never say goodbye when the session stops, and our dial must not stay hidden. `isActive` is left to
            // iOS: cleared here just after a restart, it would never come back.
            setCovering(false)
        }
        guard isConfigured, plan != nil else { return }
        // A change of the list of looks during a take waits until the take is over.
        if !snapshot.recording.isTakeRunning, let new = newPlan(), new != plan { connect(new, to: session) }
        showValues()
    }

    /// The caller follows up with `follow`.
    func setLooks(_ looks: CameraButtonLooks) { self.looks = looks }

    // MARK: Building

    private func newPlan() -> CameraButtonPlan? {
        guard let mode = snapshot.mode, let capabilities = snapshot.capabilities else { return nil }
        return CameraButtonPlan(lenses: lenses, mode: mode, capabilities: capabilities, looks: looks.items)
    }

    /// Controls that stay the same are left alone, so that a new lens doesn't take the lens picker from under the finger.
    /// New ones always go to the end, so everything after the first difference is replaced.
    private func connect(_ new: CameraButtonPlan, to session: AVCaptureSession) {
        plan = new
        let wanted = Array(new.controls.prefix(max(0, session.maxControlsCount)))
        var kept = 0
        while kept < min(entries.count, wanted.count), entries[kept].control == wanted[kept] { kept += 1 }
        for old in entries[kept...] { session.removeControl(old.object) }
        entries.removeSubrange(kept...)
        for index in entries.indices { entries[index].isStale = true }
        do {
            if session.controlsDelegate == nil {
                try ObjC.catching("setControlsDelegate") { session.setControlsDelegate(self, queue: queue) }
            }
        } catch {
            Log.error(.camera, "no delegate for the Camera Control", ["error": "\(error)"])
        }
        for control in wanted[kept...] {
            do {
                try add(control, to: session)
            } catch {
                Log.error(.camera, "control refused", ["control": control.kind.title, "error": "\(error)"])
            }
        }
        showValues()
        Log.info(.camera, "Camera Control set up", [
            "controls": entries.map(\.control.kind.title).joined(separator: " "), "most": session.maxControlsCount,
        ])
    }

    private func add(_ control: CameraButtonPlan.Control, to session: AVCaptureSession) throws {
        lastID += 1
        let id = lastID, title = control.kind.title, symbol = control.kind.symbol
        let object: AVCaptureControl
        // The actions are `@Sendable`, as everywhere in the engine: they come from a queue of iOS that targets ours.
        if control.labels.isEmpty {
            let slider = try ObjC.catching("AVCaptureSlider") { AVCaptureSlider(title, symbolName: symbol, in: 0...1) }
            try ObjC.catching("setActionQueue") {
                slider.setActionQueue(queue) { @Sendable [weak self] value in self?.moved(id, to: Double(value)) }
            }
            object = slider
        } else {
            let picker = try ObjC.catching("AVCaptureIndexPicker") {
                AVCaptureIndexPicker(title, symbolName: symbol, localizedIndexTitles: control.labels)
            }
            try ObjC.catching("setActionQueue") {
                picker.setActionQueue(queue) { @Sendable [weak self] index in self?.moved(id, to: Double(index)) }
            }
            object = picker
        }
        guard session.canAddControl(object) else {
            throw ObjCError(call: "addControl", exception: "none", reason: "canAddControl said no")
        }
        try ObjC.catching("addControl") { session.addControl(object) }
        // Both kinds start at 0.
        entries.append(Entry(id: id, control: control, object: object, shown: 0))
    }

    // MARK: Values

    /// Puts the controls where the camera is.
    private func showValues() {
        guard let plan else { return }
        let now = ContinuousClock.now
        if oldReadout != nil, snapshot.readout != oldReadout {
            oldReadout = nil
            settlesUntil = now + .seconds(Self.settleTime)
        }
        if let end = settlesUntil, end <= now { settlesUntil = nil }
        let isSettled = oldReadout == nil && settlesUntil == nil
        for index in entries.indices {
            let kind = entries[index].control.kind
            let canMove = plan.canMove(kind, in: snapshot)
            if entries[index].object.isEnabled != canMove { entries[index].object.isEnabled = canMove }
            if let end = entries[index].heldUntil, end > now { continue }
            entries[index].heldUntil = nil
            // What the camera moves by itself stands still while somebody may be about to turn it.
            if isCovering, !entries[index].isStale, plan.isAuto(kind, in: snapshot) { continue }
            guard let position = plan.position(kind, in: snapshot, activeLook: looks.activeID) else { continue }
            if isSettled { entries[index].isStale = false }
            guard !Self.isSame(position, entries[index].shown) else { continue }
            // Before the call, because iOS may answer it with an action.
            entries[index].shown = position
            set(position, on: entries[index].object)
        }
    }

    private func set(_ position: Double, on object: AVCaptureControl) {
        do {
            if let picker = object as? AVCaptureIndexPicker {
                try ObjC.catching("selectedIndex") { picker.selectedIndex = Int(position) }
            } else if let slider = object as? AVCaptureSlider {
                try ObjC.catching("slider value") { slider.value = Float(min(1, max(0, position))) }
            }
        } catch {
            Log.error(.camera, "control not moved", ["position": position, "error": "\(error)"])
        }
    }

    /// The slider counts in `Float`.
    private static func isSame(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-4 }

    private func moved(_ id: Int, to position: Double) {
        // A control that was replaced meanwhile isn't in the list any more. And nobody can turn one that isn't active,
        // so that would be the echo of a value set here. Taken for a wish, it would switch auto off.
        guard isActive || isCovering, let plan, let index = entries.firstIndex(where: { $0.id == id }),
              !Self.isSame(position, entries[index].shown),
              let action = plan.action(entries[index].control.kind, at: position) else { return }
        entries[index].shown = position
        entries[index].isStale = true
        entries[index].heldUntil = .now + .seconds(Self.holdTime)
        send.yield(action)
        planCheck()
    }

    /// The camera may refuse a value without anything changing in the snapshot, so nothing else would look again.
    private func planCheck() {
        guard !isCheckPlanned else { return }
        isCheckPlanned = true
        queue.asyncAfter(deadline: .now() + Self.holdTime + 0.05) { @Sendable [weak self] in
            guard let self else { return }
            self.isCheckPlanned = false
            self.showValues()
            if self.entries.contains(where: { $0.heldUntil != nil }) { self.planCheck() }
        }
    }

    // MARK: The overlay

    func sessionControlsDidBecomeActive(_ session: AVCaptureSession) { isActive = true }

    func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) { setCovering(true) }

    func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) { setCovering(false) }

    func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {
        isActive = false
        setCovering(false)
    }

    private func setCovering(_ new: Bool) {
        guard new != isCovering else { return }
        isCovering = new
        send.yield(.covers(new))
        if !new { showValues() }
    }
}

extension CaptureEngine: CameraButtonHosting {
    func buttonActions() -> AsyncStream<CameraButtonAction> {
        let changes = state.stream()
        Task { [weak self] in
            for await _ in changes { await self?.followButton() }
        }
        return controlPanel.actions
    }

    func show(looks: CameraButtonLooks) {
        controlPanel.setLooks(looks)
        followButton()
    }

    /// Takes the newest snapshot. One from the stream may be older than the session's setup.
    private func followButton() {
        controlPanel.follow(state.value, on: session, isConfigured: isConfigured)
    }

    /// Part of `configure`, inside its configuration block. The snapshot still describes the old setup there.
    func configureButton(for camera: AVCaptureDevice, format: AVCaptureDevice.Format, mode: CaptureMode, stop: FocalStop,
                         layout: CaptureLayout) {
        var next = state.value
        next.mode = mode
        next.stop = stop
        next.layout = layout
        next.capabilities = capabilities(of: stop.lens, camera: camera, format: format)
        controlPanel.configure(session, for: next, lenses: Set(Lens.allCases.filter { FormatCatalog.device(for: $0) != nil }))
    }
}

/// Passes on what the button does, to the same places as the dial, the lens rail and the strip of looks.
@MainActor final class CameraButtonModel {
    /// Every step of the picker is an action, and a new lens restarts the camera. So only the one it stops on counts.
    static let lensDelay = Duration.milliseconds(250)

    private let camera: CameraModel
    private let dial: DialModel
    private let looks: LooksModel
    private let screen: MainScreenModel
    private let takes: TakesModel
    private let calibration: CalibrationModel
    private let bench: BenchRunner
    private let banner: BannerModel
    private let looksToShow: AsyncStream<CameraButtonLooks>.Continuation
    private var lastLooks: CameraButtonLooks?
    private var lensTask: Task<Void, Never>?

    init(host: any CameraButtonHosting, camera: CameraModel, dial: DialModel, looks: LooksModel, screen: MainScreenModel,
         takes: TakesModel, calibration: CalibrationModel, bench: BenchRunner, banner: BannerModel) {
        self.camera = camera
        self.dial = dial
        self.looks = looks
        self.screen = screen
        self.takes = takes
        self.calibration = calibration
        self.bench = bench
        self.banner = banner
        let (stream, continuation) = AsyncStream.makeStream(of: CameraButtonLooks.self, bufferingPolicy: .bufferingNewest(1))
        looksToShow = continuation
        Task { [weak self] in
            for await action in await host.buttonActions() {
                guard let self else { return }
                self.perform(action)
            }
        }
        Task {
            for await looks in stream { await host.show(looks: looks) }
        }
        followLooks()
    }

    deinit { looksToShow.finish() }

    private func perform(_ action: CameraButtonAction) {
        if case .covers(let isCovered) = action {
            dial.isCoveredBySystem = isCovered
            return
        }
        // These set every value themselves, and a touch of the button would spoil the measurement.
        guard !calibration.isRunning, !bench.isOpen else { return }
        switch action {
        case .lens(let stop):
            lensTask?.cancel()
            lensTask = Task { [weak self] in
                try? await Task.sleep(for: Self.lensDelay)
                guard let self, !Task.isCancelled, !self.calibration.isRunning, !self.bench.isOpen else { return }
                self.screen.select(stop)       // says why, when a lens is blocked
            }
        case .iris(let value): camera.setIris(.manual(value))
        case .shutter(let seconds): camera.setShutter(seconds: .manual(seconds))
        case .iso(let value): camera.setISO(.manual(value))
        case .focus(let position): camera.setFocus(.manual(position))
        case .look(let id):
            guard takes.bakedLook == nil else {
                banner.show(TakesModel.bakedLookStays)
                if let lastLooks { looksToShow.yield(lastLooks) }       // puts the picker back
                return
            }
            guard let id else { return looks.apply(nil) }
            if let look = looks.looks.first(where: { $0.id == id }) { looks.apply(look) }
        case .covers: break
        }
    }

    /// Sends the looks now, and again after every change.
    private func followLooks() {
        let current = withObservationTracking {
            CameraButtonLooks(items: looks.looks.map { .init(id: $0.id, name: $0.name) }, activeID: looks.active?.id)
        } onChange: { [weak self] in
            // Called just before the change, so the new value is read one step later.
            Task { @MainActor [weak self] in self?.followLooks() }
        }
        guard current != lastLooks else { return }
        lastLooks = current
        looksToShow.yield(current)
    }
}
