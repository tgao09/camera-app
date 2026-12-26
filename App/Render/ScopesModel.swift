import CamCore
import Observation

/// Which overlays are on, and the histogram. The switches of zebras, false color, histogram and grid survive a relaunch.
@MainActor @Observable final class ScopesModel {
    var desqueeze: Double = 1             // anamorphic, 1 = off, set by WP-53

    /// The newest one, about 12 times a second. nil while it is off, and until the first frame.
    private(set) var histogram: HistogramReading?
    let level = LevelModel()

    /// Gets every frame, for the histogram.
    @ObservationIgnored let consumer: (any FrameConsumer)?
    @ObservationIgnored private let counter: HistogramCounter
    @ObservationIgnored private let settings: SettingsModel

    init(settings: SettingsModel) {
        self.settings = settings
        let counter = HistogramCounter()
        self.counter = counter
        consumer = counter
        counter.setEnabled(settings.showsHistogram)
        let readings = counter.readings.stream()
        Task { [weak self] in
            for await reading in readings {
                guard let self else { return }
                // The last frame may finish after the histogram was switched off.
                if self.showsHistogram { self.histogram = reading }
            }
        }
    }

    var showsZebras: Bool {
        get { settings.showsZebras }
        set { settings.showsZebras = newValue }
    }

    var showsFalseColour: Bool {
        get { settings.showsFalseColour }
        set { settings.showsFalseColour = newValue }
    }

    var showsGrid: Bool {
        get { settings.showsGrid }
        set { settings.showsGrid = newValue }
    }

    var showsHistogram: Bool {
        get { settings.showsHistogram }
        set {
            settings.showsHistogram = newValue
            counter.setEnabled(newValue)
            histogram = nil
        }
    }
}
