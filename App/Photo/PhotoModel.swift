import CamCore
import Observation

/// Photo mode, pending develops, last picture. WP-31 fills it.
@MainActor @Observable final class PhotoModel {
    /// Why the shutter is off, in plain words. nil = ready.
    var blockedReason: String?

    init() {}

    /// What the shutter and the volume buttons do in Photo.
    func capture() async {}
}
