import CamCore
import Observation

/// All looks, and the active one for video and for photo. WP-22 fills it, then WP-42.
@MainActor @Observable final class LooksModel {
    var looks: [Look] = []
    var videoLook: Look?                  // nil = the normal view
    var photoLook: Look?

    init() {}
}
