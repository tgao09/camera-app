import Foundation
import Synchronization

/// Draws nothing and counts frames. Only for tests, the app uses `PreviewRenderer`.
final class FakePreview: PreviewRendering {
    private struct State {
        var stats = PreviewStats()
        var settings = PreviewSettings()
    }
    private let state = Mutex(State())

    /// The last settings it was given, for tests.
    var settings: PreviewSettings { state.withLock { $0.settings } }

    func consume(_ frame: CameraFrame) { state.withLock { $0.stats.drawn += 1 } }
    func update(_ settings: PreviewSettings) { state.withLock { $0.settings = settings } }
    func stats() -> PreviewStats { state.withLock { $0.stats } }
    func setLookRenderers(cube: (any LookRendering)?, film: (any LookRendering)?) {}
}
