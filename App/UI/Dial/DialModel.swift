import CamCore
import Observation

/// The five values of the pill, in the order they are shown.
enum DialControl: CaseIterable, Sendable {
    case iris, shutter, iso, focus, whiteBalance

    var name: String {
        switch self {
        case .iris: "Iris"
        case .shutter: "Shutter"
        case .iso: "ISO"
        case .focus: "Focus"
        case .whiteBalance: "White balance"
        }
    }

    init(_ control: ExposureControl) {
        self = switch control {
        case .iris: .iris
        case .shutter: .shutter
        case .iso: .iso
        }
    }
}

/// Which value has the dial, and its position. Dial moves become requests to `CameraModel`, at most 30 a second.
@MainActor @Observable final class DialModel {
    /// What the dial can turn. White balance has two: temperature, and tint behind a second tap.
    enum Axis: CaseIterable, Sendable { case iris, shutter, iso, focus, kelvin, tint }

    /// Counts up whenever an entry passes the centre mark by hand, for the haptics.
    struct Tick: Equatable {
        var count = 0
        var isMajor = false
    }
    struct Note: Equatable {
        var text: String
        var number: Int
    }
    private struct Motion {
        var axis: Axis
        var position: Double
        var isFine = false      // stays on until the drag ends, because two fingers never lift at the same moment
    }
    private struct Place: Equatable {
        var lens: Lens
        var mode: CaptureMode?
    }
    private struct ScaleCache {
        var capabilities: LensCapabilities
        var mode: CaptureMode
        var scales: [Axis: DialScale] = [:]
    }

    static let quickKelvins: [Double] = [3200, 4300, 5600, 6500]
    static let requestsPerSecond = 30.0
    private static let doubleTapTime = 0.3
    /// How long the dial shows the dialled value while the camera hasn't confirmed it.
    private static let confirmTime = 1.0
    private static let checkTime = 0.3
    private static let exposureAxes: Set<Axis> = [.iris, .shutter, .iso]
    private static let noteTime = Duration.seconds(4)

    private(set) var owner: DialControl?
    private(set) var showsTint = false
    /// The Camera Control button has its own overlay. WP-26 sets this while it is on screen.
    var isCoveredBySystem = false {
        didSet { if isCoveredBySystem { endMotion() } }
    }
    private(set) var note: Note?
    private(set) var tick = Tick()
    /// Goes up by one each time the camera changes this value by itself. The pill flashes on every change.
    private(set) var flashes: [DialControl: Int] = [:]

    private var motion: Motion?
    /// Dialled values that the camera hasn't confirmed yet.
    private var held: [Axis: Double] = [:]
    private var showsTimeInVideo = false
    private var showsAngleInPhoto = false

    @ObservationIgnored private let camera: CameraModel
    @ObservationIgnored private let clock = ContinuousClock()
    @ObservationIgnored private let started: ContinuousClock.Instant
    @ObservationIgnored private var limiter = SendLimiter(perSecond: DialModel.requestsPerSecond)
    @ObservationIgnored private var pending: (axis: Axis, value: Double)?
    @ObservationIgnored private var sendTask: Task<Void, Never>?
    @ObservationIgnored private var glideTask: Task<Void, Never>?
    @ObservationIgnored private var confirmTask: Task<Void, Never>?
    /// The first exposure request without an answer. Until the camera had time, the snapshot may show an older refusal.
    @ObservationIgnored private var waitingSince = 0.0
    @ObservationIgnored private var lastSend = 0.0
    /// A value just given back to auto, until the camera has done it.
    @ObservationIgnored private var wantedAuto: ExposureControl?
    @ObservationIgnored private var noteTask: Task<Void, Never>?
    @ObservationIgnored private var lastTap: (control: DialControl, time: Double, ownerBefore: DialControl?)?
    @ObservationIgnored private var lastPlace: Place?
    @ObservationIgnored private var lastChange: ExposureResolution?
    @ObservationIgnored private var cache: ScaleCache?

    init(camera: CameraModel) {
        self.camera = camera
        started = clock.now
        followCamera()
    }

    // MARK: What the pill shows

    func isAuto(_ control: DialControl) -> Bool {
        let snapshot = camera.snapshot
        switch control {
        case .iris: return held[.iris] == nil && snapshot.exposure.aperture == .auto
        case .shutter: return held[.shutter] == nil && snapshot.exposure.shutterSeconds == .auto
        case .iso: return held[.iso] == nil && snapshot.exposure.iso == .auto
        case .focus:
            if held[.focus] != nil { return false }
            if case .manual = snapshot.focus { return false }
            return true
        case .whiteBalance: return held[.kelvin] == nil && held[.tint] == nil && snapshot.whiteBalance == .auto
        }
    }

    /// The value as text, without the `A` for auto. Focus starts with `F` on auto, so that the two read `AF`.
    func text(_ control: DialControl) -> String {
        guard let value = value(axis(of: control, tint: false)) else { return "–" }
        switch control {
        case .iris: return DialLabel.iris(value)
        case .shutter: return shutterText(seconds: value)
        case .iso: return "ISO " + DialLabel.iso(value)
        case .focus: return (isAuto(.focus) ? "F " : "MF ") + DialLabel.focus((value * 100).rounded() / 100)
        case .whiteBalance: return DialLabel.kelvin(isAuto(.whiteBalance) ? (value / 10).rounded() * 10 : value)
        }
    }

    var tintText: String { DialLabel.tint(value(.tint) ?? 0) }

    /// Why this value can't move right now, or nil when it can.
    func unavailableReason(_ control: DialControl) -> String? {
        let snapshot = camera.snapshot
        guard let capabilities = snapshot.capabilities, let readout = snapshot.readout, snapshot.mode != nil else {
            return "The camera isn’t ready yet."
        }
        switch control {
        case .iris where hasFixedIris(capabilities):
            let millimetres = switch capabilities.lens {
            case .ultraWide13: 13
            case .wide24: 24
            case .tele100: 100
            }
            let iris = DialLabel.iris(capabilities.apertureStops.first ?? readout.aperture)
            return "The \(millimetres) mm lens has a fixed iris, \(iris)."
        case .focus where !capabilities.supportsManualFocus:
            return "This lens can’t be focused by hand."
        default:
            return nil
        }
    }

    // MARK: What the dial shows

    var axis: Axis? { owner.map { axis(of: $0, tint: showsTint) } }

    /// nil while the dial is hidden.
    var scale: DialScale? { axis.flatMap { scale(for: $0) } }

    /// Where the centre mark stands on the scale, counted in entries.
    var position: Double {
        guard let axis, let scale = scale(for: axis) else { return 0 }
        if let motion, motion.axis == axis { return motion.position }
        return Double(index(of: axis, on: scale))
    }

    var dialName: String { axis == .tint ? "Tint" : owner?.name ?? "" }
    var dialText: String { axis == .tint ? tintText : owner.map { text($0) } ?? "" }

    /// The label has to be there even when others crowd it out: 180° is what most people look for.
    var preferredLabel: Int? {
        guard axis == .shutter, isVideo else { return nil }
        return scale?.entries.firstIndex { abs(Shutter.angle(seconds: $0.value, fps: camera.framesPerSecond) - 180) < 0.05 }
    }

    // MARK: Taps

    /// The first tap acts at once. A second one soon after turns the pair into a double tap, so nothing has to wait.
    func tap(_ control: DialControl) {
        if let reason = unavailableReason(control) {
            lastTap = nil
            show(reason)
            return
        }
        let now = seconds()
        if let first = lastTap, first.control == control, now - first.time < Self.doubleTapTime {
            lastTap = nil
            let becomesManual = isAuto(control)
            toggleAuto(control)
            // A value that was just made manual keeps the dial, because turning it comes next.
            give(to: becomesManual ? control : first.ownerBefore)
        } else {
            lastTap = (control, now, owner)
            give(to: owner == control ? nil : control)
        }
    }

    func toggleAuto(_ control: DialControl) {
        if let reason = unavailableReason(control) { return show(reason) }
        let snapshot = camera.snapshot
        guard let readout = snapshot.readout else { return }
        switch control {
        case .iris: toggleAuto(.iris, .iris, readout) { camera.setIris(.auto) }
        case .shutter: toggleAuto(.shutter, .shutter, readout) { camera.setShutter(seconds: .auto) }
        case .iso: toggleAuto(.iso, .iso, readout) { camera.setISO(.auto) }
        case .focus:
            let current = held[.focus].map(FocusRequest.manual) ?? snapshot.focus
            letGo(of: [.focus])
            if case .manual(let position) = ExposureLogic.toggleAuto(current, readout: readout) {
                submit(.focus, position)
            } else {
                camera.setFocus(.continuous)
            }
        case .whiteBalance:
            let isAuto = isAuto(.whiteBalance)
            letGo(of: [.kelvin, .tint])
            if isAuto {
                // Tint is held as well, because its live reading can move before the camera has the request.
                held[.tint] = readout.tint
                submit(.kelvin, readout.kelvin)
            } else {
                camera.setWhiteBalance(.auto)
            }
        }
    }

    private func toggleAuto(_ control: ExposureControl, _ axis: Axis, _ readout: CameraReadout, setAuto: () -> Void) {
        // A value that is still on its way to the camera counts as manual, whatever the snapshot says.
        let request = held[axis].map { ExposureLogic.setting(control, to: .manual($0), in: camera.snapshot.exposure) }
            ?? camera.snapshot.exposure
        let next = ExposureLogic.toggleAuto(control, in: request, readout: readout)
        let setting = switch control {
        case .iris: next.aperture
        case .shutter: next.shutterSeconds
        case .iso: next.iso
        }
        letGo(of: [axis])
        if let value = setting.manualValue { submit(axis, value) } else {
            setAuto()
            wantedAuto = control
            lastSend = seconds()
            waitingSince = lastSend
            waitForConfirmation()
        }
    }

    /// Long press on the shutter: angle or time.
    func switchShutterLabel() {
        if isVideo { showsTimeInVideo.toggle() } else { showsAngleInPhoto.toggle() }
    }

    var shutterShowsAngle: Bool { isVideo ? !showsTimeInVideo : showsAngleInPhoto }

    func toggleTint() {
        guard owner == .whiteBalance else { return }
        endMotion()
        showsTint.toggle()
    }

    /// All five values are on the screen, not only the ones set by hand.
    var showsAll = false

    func close() {
        give(to: nil)
        showsAll = false
    }

    private func give(to control: DialControl?) {
        guard control != owner else { return }
        endMotion()
        owner = control
        showsTint = false
    }

    // MARK: White balance stops

    func setQuickKelvin(_ kelvin: Double) {
        guard unavailableReason(.whiteBalance) == nil else { return }
        // Tint found by auto belongs to another light. Tint set by hand stays.
        var tint = held[.tint] ?? 0
        if held[.tint] == nil, case .manual(_, let current) = camera.snapshot.whiteBalance { tint = current }
        letGo(of: [.kelvin, .tint])
        showsTint = false
        held[.tint] = tint
        submit(.kelvin, kelvin)
    }

    var isWhiteBalanceLocked: Bool {
        held[.kelvin] == nil && held[.tint] == nil && camera.snapshot.whiteBalance == .lockCurrent
    }
    var canLockWhiteBalance: Bool { isAuto(.whiteBalance) || isWhiteBalanceLocked }

    /// Holds what auto found. A second tap goes back to auto.
    func toggleWhiteBalanceLock() {
        if let reason = unavailableReason(.whiteBalance) { return show(reason) }
        guard canLockWhiteBalance else { return show("White balance is already set by hand.") }
        endMotion()
        camera.setWhiteBalance(isWhiteBalanceLocked ? .auto : .lockCurrent)
    }

    // MARK: Moving the dial

    func beginDrag() {
        glideTask?.cancel()
        glideTask = nil
        guard let axis, scale != nil else { return }
        motion = Motion(axis: axis, position: position)
    }

    /// `points` since the last call, to the right.
    func drag(by points: Double, isFine: Bool) {
        // No motion: the camera refused a value during this drag, and the dial went back to the old one.
        guard var next = motion, let scale = scale(for: next.axis) else { return }
        next.isFine = next.isFine || isFine
        next.position = DialMotion.position(next.position, draggedBy: points, isFine: next.isFine,
                                            count: scale.entries.count)
        move(to: next, on: scale)
    }

    /// `velocity` in points a second.
    func endDrag(velocity: Double) {
        guard let motion, let scale = scale(for: motion.axis) else { return }
        let glide = DialGlide(from: motion.position,
                              velocity: DialMotion.entries(points: velocity, isFine: motion.isFine),
                              count: scale.entries.count)
        let start = seconds()
        glideTask?.cancel()
        glideTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.advance(glide, since: start) else { return }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
    }

    /// A finger on a dial that still runs stops it on the entry it shows.
    func stopGlide() {
        if glideTask != nil { endMotion() }
    }

    /// The dial left the screen, and with it the finger.
    func dialDisappeared() { endMotion() }

    /// One entry up or down, for VoiceOver.
    func adjust(_ control: DialControl, by steps: Int) {
        if let reason = unavailableReason(control) { return show(reason) }
        endMotion()
        let axis = axis(of: control, tint: showsTint && owner == control)
        guard let scale = scale(for: axis) else { return }
        let old = index(of: axis, on: scale)
        let new = min(scale.entries.count - 1, max(0, old + steps))
        guard new != old else { return }
        countTick(isMajor: scale.entries[new].isMajor)
        submit(axis, scale.entries[new].value)
    }

    /// False once the dial has stopped.
    private func advance(_ glide: DialGlide, since start: Double) -> Bool {
        guard var next = motion, let scale = scale(for: next.axis) else { return false }
        let position = glide.position(after: seconds() - start)
        next.position = position ?? glide.target
        move(to: next, on: scale)
        if position == nil { endMotion() }
        return position != nil
    }

    private func move(to next: Motion, on scale: DialScale) {
        guard let old = motion else { return }
        motion = next
        let from = Int(old.position.rounded()), to = Int(next.position.rounded())
        guard from != to, scale.entries.indices.contains(to) else { return }
        let passed = from < to ? (from + 1)...to : to...(from - 1)
        countTick(isMajor: passed.contains { scale.entries.indices.contains($0) && scale.entries[$0].isMajor })
        submit(next.axis, scale.entries[to].value)
    }

    private func countTick(isMajor: Bool) { tick = Tick(count: tick.count + 1, isMajor: isMajor) }

    /// Ends a drag or a glide. The last value stays and still reaches the camera.
    private func endMotion() {
        glideTask?.cancel()
        glideTask = nil
        guard motion != nil else { return }
        motion = nil
        if !held.isEmpty { waitForConfirmation() }
    }

    /// Forgets what the camera hasn't confirmed, so the dial shows what the camera really does.
    private func letGo(of axes: Set<Axis> = Set(Axis.allCases)) {
        if let motion, axes.contains(motion.axis) { endMotion() }
        if let waiting = pending, axes.contains(waiting.axis) { pending = nil }
        for axis in axes { held[axis] = nil }
    }

    // MARK: Sending

    private func submit(_ axis: Axis, _ value: Double) {
        if let waiting = pending, waiting.axis != axis { send(waiting.axis, waiting.value) }
        if Self.exposureAxes.contains(axis) {
            wantedAuto = nil
            if Self.exposureAxes.isDisjoint(with: held.keys) { waitingSince = seconds() }
        }
        held[axis] = value
        pending = (axis, value)
        flush()
    }

    /// Sends the newest value now, or as soon as the limit allows. Older ones that are still waiting are skipped.
    private func flush() {
        // A running wait sends whatever is newest when it ends.
        guard sendTask == nil, let next = pending else { return }
        let wait = limiter.wait(at: seconds())
        if wait == 0 {
            pending = nil
            send(next.axis, next.value)
            lastSend = seconds()
            waitForConfirmation()
        } else {
            sendTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard let self else { return }
                self.sendTask = nil
                self.flush()
            }
        }
    }

    private func send(_ axis: Axis, _ value: Double) {
        switch axis {
        case .iris: camera.setIris(.manual(value))
        case .shutter: camera.setShutter(seconds: .manual(value))
        case .iso: camera.setISO(.manual(value))
        case .focus: camera.setFocus(.manual(value))
        case .kelvin: camera.setWhiteBalance(.manual(kelvin: value, tint: self.value(.tint) ?? 0))
        case .tint: camera.setWhiteBalance(.manual(kelvin: self.value(.kelvin) ?? 5600, tint: value))
        }
    }

    // MARK: Following the camera

    private func followCamera() {
        withObservationTracking { _ = camera.snapshot } onChange: { [weak self] in
            // Called just before the change, so the new snapshot is read one step later.
            Task { @MainActor [weak self] in self?.followCamera() }
        }
        snapshotChanged()
    }

    private func snapshotChanged() {
        let snapshot = camera.snapshot
        let place = Place(lens: snapshot.stop.lens, mode: snapshot.mode)
        if place != lastPlace {
            lastPlace = place
            letGo()     // another lens or mode has other scales
        }
        if let owner, unavailableReason(owner) != nil { give(to: nil) }
        if snapshot.exposureChange != lastChange {
            lastChange = snapshot.exposureChange
            if let change = lastChange {
                if let control = wantedAuto, refusesAuto(control, change) {
                    giveAllBack(for: control)
                } else {
                    announce(change)
                }
            }
        }
        guard motion == nil else { return }
        let confirmed = held.filter { axis, value in
            // The camera rounds a time to its own clock, so it may miss the entry by a hair.
            pending?.axis != axis && requestedValue(axis).map { abs($0 - value) <= max(1e-4, abs(value) * 1e-3) } == true
        }
        for axis in confirmed.keys { held[axis] = nil }
    }

    private func announce(_ change: ExposureResolution) {
        guard let text = change.note else { return }
        // While the dial turns, the same change can come back with every request. It flashes once.
        if note?.text != text {
            for control in change.madeManual + change.madeAuto { flashes[DialControl(control), default: 0] += 1 }
        }
        show(text)
        if wasTurnedDown(change) { letGo(of: Self.exposureAxes) }
    }

    /// The camera didn't keep the value that was just dialled.
    private func wasTurnedDown(_ change: ExposureResolution) -> Bool {
        let dialled = Self.exposureAxes.intersection(held.keys)
        guard !dialled.isEmpty else { return false }
        return change.wasRefused || change.madeAuto.contains { dialled.contains(axis(of: DialControl($0), tint: false)) }
    }

    /// Two refusals in a row look the same in the snapshot, so whatever isn't confirmed is checked again.
    private func waitForConfirmation() {
        guard confirmTask == nil else { return }
        confirmTask = Task { [weak self] in
            repeat { try? await Task.sleep(for: .seconds(Self.checkTime)) } while self?.checkConfirmation() == false
            self?.confirmTask = nil
        }
    }

    /// True when nothing is left to wait for.
    private func checkConfirmation() -> Bool {
        let change = seconds() - waitingSince < Self.checkTime ? nil : camera.snapshot.exposureChange
        if let control = wantedAuto, let change, refusesAuto(control, change) {
            giveAllBack(for: control)
        } else if let change, wasTurnedDown(change) {
            announce(change)
        } else if motion == nil, pending == nil, seconds() - lastSend > Self.confirmTime {
            held = [:]
        }
        if seconds() - lastSend > Self.confirmTime { wantedAuto = nil }
        return held.isEmpty && wantedAuto == nil
    }

    // MARK: Back to auto

    private func refusesAuto(_ control: ExposureControl, _ change: ExposureResolution) -> Bool {
        change.wasRefused || change.madeManual.contains(control)
    }

    /// The camera would make the value manual again as long as another one is manual. Without this, a mode that
    /// takes no mix would never get back to auto.
    private func giveAllBack(for control: ExposureControl) {
        let exposure = camera.snapshot.exposure
        wantedAuto = nil
        letGo(of: Self.exposureAxes)
        let others = ExposureControl.allCases.filter { other in
            other != control && requestedValue(axis(of: DialControl(other), tint: false)) != nil
        }
        for other in others { flashes[DialControl(other), default: 0] += 1 }
        camera.setExposure(ExposureRequest(biasEV: exposure.biasEV))
        show("This mode can’t mix auto and manual that way. Iris, shutter and ISO are on auto.")
    }

    private func show(_ text: String) {
        note = Note(text: text, number: (note?.number ?? 0) + 1)
        noteTask?.cancel()
        noteTask = Task { [weak self] in
            try? await Task.sleep(for: Self.noteTime)
            guard !Task.isCancelled else { return }
            self?.note = nil
        }
    }

    // MARK: Values

    private var isVideo: Bool {
        if case .photo = camera.snapshot.mode { false } else { true }
    }

    private func seconds() -> Double { started.duration(to: clock.now) / .seconds(1) }

    private func axis(of control: DialControl, tint: Bool) -> Axis {
        switch control {
        case .iris: .iris
        case .shutter: .shutter
        case .iso: .iso
        case .focus: .focus
        case .whiteBalance: tint ? .tint : .kelvin
        }
    }

    private func hasFixedIris(_ capabilities: LensCapabilities) -> Bool {
        capabilities.apertureStops.count == 1
            || capabilities.apertureRange.lowerBound == capabilities.apertureRange.upperBound
    }

    private func value(_ axis: Axis) -> Double? {
        if let value = held[axis] { return value }
        let snapshot = camera.snapshot
        // A fixed iris shows its real f-number even while a request from another lens is still set.
        if axis == .iris, let capabilities = snapshot.capabilities, hasFixedIris(capabilities) {
            return snapshot.readout?.aperture
        }
        if let value = requestedValue(axis) { return value }
        guard let readout = snapshot.readout else { return nil }
        return switch axis {
        case .iris: readout.aperture
        case .shutter: readout.shutterSeconds
        case .iso: readout.iso
        case .focus: readout.lensPosition
        case .kelvin: readout.kelvin
        case .tint: readout.tint
        }
    }

    /// The manual value the camera has accepted.
    private func requestedValue(_ axis: Axis) -> Double? {
        let snapshot = camera.snapshot
        switch axis {
        case .iris: return snapshot.exposure.aperture.manualValue
        case .shutter: return snapshot.exposure.shutterSeconds.manualValue
        case .iso: return snapshot.exposure.iso.manualValue
        case .focus:
            if case .manual(let position) = snapshot.focus { return position }
        case .kelvin:
            if case .manual(let kelvin, _) = snapshot.whiteBalance { return kelvin }
        case .tint:
            if case .manual(_, let tint) = snapshot.whiteBalance { return tint }
        }
        return nil
    }

    private func shutterText(seconds: Double) -> String {
        shutterShowsAngle
            ? DialLabel.angle(degrees: Shutter.angle(seconds: seconds, fps: camera.framesPerSecond))
            : DialLabel.time(seconds: seconds)
    }

    private func index(of axis: Axis, on scale: DialScale) -> Int { value(axis).map { scale.nearestIndex(to: $0) } ?? 0 }

    private func scale(for axis: Axis) -> DialScale? {
        switch axis {
        case .focus: return .focus
        case .kelvin: return .whiteBalance
        case .tint: return .tint
        case .iris, .shutter, .iso: break
        }
        guard let capabilities = camera.snapshot.capabilities, let mode = camera.snapshot.mode else { return nil }
        // The screen asks for the scale with every frame of a drag.
        if cache?.capabilities != capabilities || cache?.mode != mode {
            cache = ScaleCache(capabilities: capabilities, mode: mode)
        }
        if let scale = cache?.scales[axis] { return scale }
        let scale: DialScale = switch axis {
        case .iris: .iris(capabilities)
        case .shutter: .shutter(capabilities, mode: mode)
        default: .iso(capabilities)
        }
        cache?.scales[axis] = scale
        return scale
    }

    /// Shutter entries carry both labels. This one is on now.
    func label(of entry: DialScale.Entry) -> String {
        guard axis == .shutter, shutterShowsAngle != isVideo else { return entry.label }
        return entry.otherLabel ?? entry.label
    }
}
