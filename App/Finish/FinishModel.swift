import CamCore
import Observation

/// The queue of finished copies and its progress. WP-41 fills it.
@MainActor @Observable final class FinishModel {
    init() {}

    /// Called after every take that has a picture. WP-41 adds a job here.
    func takeFinished(_ take: LibraryTake) {}
}
