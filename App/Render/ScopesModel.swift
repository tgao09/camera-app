import CamCore
import Observation

/// Which overlays are on, and the histogram. WP-43 fills it.
@MainActor @Observable final class ScopesModel {
    var showsZebras = true
    var showsFalseColour = false
    var desqueeze: Double = 1             // anamorphic, 1 = off, set by WP-53

    /// Gets every frame, for the histogram. WP-43 makes the real one.
    @ObservationIgnored let consumer: (any FrameConsumer)? = nil

    init() {}
}
