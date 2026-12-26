import CamCore

enum Recorders {
    /// Picks the recorder for one take: by the plan first, then by the layout.
    static func factory(settings: SettingsStore, storage: ProStorage) -> RecorderFactory {
        { plan, layout in
            if plan.bakesLook { throw RecordError.notAvailableYet("Recording the look into the file") }     // WP-51
            if plan.mode.source == .ownLogOpenGate { throw RecordError.notAvailableYet("Full-size Log") }   // WP-50
            if layout == .movieFile { return MovieFileRecorder(settings: settings, storage: storage) }
            return SampleRecorder(settings: settings, storage: storage)
        }
    }
}
