import CamCore
import CoreGraphics
import Observation

/// The focus box on the picture: tap to focus, hold to lock.
@MainActor @Observable final class FocusModel {
    struct Box: Equatable {
        /// 0...1 on the picture as seen on the screen, so the box stays on its spot when the picture moves.
        var place: CGPoint
        var isLocked = false
    }

    private(set) var box: Box?

    /// A finger on the brightness slider keeps the box on the screen.
    @ObservationIgnored var isHeld = false {
        didSet { keepVisible() }
    }

    @ObservationIgnored private let camera: CameraModel
    @ObservationIgnored private var hiding: Task<Void, Never>?
    @ObservationIgnored private var locking: Task<Void, Never>?
    @ObservationIgnored private var lockedPosition: Double?

    init(camera: CameraModel) { self.camera = camera }

    func tap(at place: CGPoint, camera point: UnitPoint2) {
        locking?.cancel()
        lockedPosition = nil
        isHeld = false
        box = Box(place: place)
        camera.tapFocus(point)
        keepVisible()
    }

    /// Focuses there first, and then holds the lens where it ended up.
    func hold(at place: CGPoint, camera point: UnitPoint2) {
        tap(at: place, camera: point)
        locking = Task { [weak self] in
            // The camera needs a moment before it reports that it is focusing.
            try? await Task.sleep(for: .milliseconds(300))
            let deadline = ContinuousClock.now + .seconds(2)
            while !Task.isCancelled, self?.camera.snapshot.readout?.isFocusing == true, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard !Task.isCancelled, let self else { return }
            self.lock()
        }
    }

    private func lock() {
        // A lens without manual focus stays where the single autofocus run left it, which is a lock as well.
        if let position = camera.snapshot.readout?.lensPosition, camera.snapshot.capabilities?.supportsManualFocus == true {
            lockedPosition = position
            camera.setFocus(.manual(position))
        }
        box?.isLocked = true
        hiding?.cancel()
    }

    /// Starts the 4 seconds again. A locked box stays.
    func keepVisible() {
        hiding?.cancel()
        guard !isHeld, box?.isLocked == false else { return }
        hiding = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            if self?.box?.isLocked == false { self?.box = nil }
        }
    }

    /// Another lens, another mode, or the dial took the focus over: the box no longer says anything true.
    func clear() {
        hiding?.cancel()
        locking?.cancel()
        lockedPosition = nil
        isHeld = false
        box = nil
    }

    func focusChanged(to request: FocusRequest) {
        switch request {
        case .point: break
        case .continuous: clear()
        case .manual(let position):
            if let lockedPosition, abs(lockedPosition - position) < 0.001 { return }
            clear()
        }
    }
}
