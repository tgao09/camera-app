import CamCore
import Synchronization

/// Notes every change of ISO, shutter and iris during a take, for its details.
final class TakeExposures: FrameConsumer {
    private struct State {
        var isOn = false
        var entries: [ExposureEntry] = []
    }
    private let state = Mutex(State())

    func begin() { state.withLock { $0 = State(isOn: true) } }

    func end() -> [ExposureEntry] {
        state.withLock { state in
            defer { state = State() }
            return state.entries
        }
    }

    func consume(_ frame: CameraFrame) {
        // A RAW take has a second, small stream for the preview. Its values may differ a little, so only one counts.
        guard frame.kind != .rawPreviewYCbCr else { return }
        state.withLock { if $0.isOn { $0.entries.note(frame.info) } }
    }
}
