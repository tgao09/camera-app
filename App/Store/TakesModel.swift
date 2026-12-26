import CamCore
import Observation

/// Record state, time left, the take list. WP-25 fills it.
@MainActor @Observable final class TakesModel {
    var status = RecorderStatus.idle
    var secondsLeft: Double?              // nil = not known yet
    /// Why the record button is off, in plain words. nil = ready.
    var blockedReason: String?
    var takes: [TakeResult] = []          // newest first

    init() {}

    /// What the record button and the volume buttons do.
    func toggleRecording() async {}
}
