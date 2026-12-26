import CamCore
import Observation

/// One clip calibration per lens, and the progress of a run. WP-23 fills it.
@MainActor @Observable final class CalibrationModel {
    var measured: [Lens: LensCalibration] = [:]

    init() {}

    /// The measured one, or the built-in default, whose `measuredAt` is nil.
    func calibration(for lens: Lens) -> LensCalibration { measured[lens] ?? .builtIn(lens) }
}
