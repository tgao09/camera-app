import CamCore

enum Recorders {
    /// Picks the recorder for one take: by the plan first, then by the layout.
    static func factory(settings: SettingsStore, storage: ProStorage, calibrations: CalibrationStore, luts: LUTFiles) -> RecorderFactory {
        { plan, layout in
            if plan.bakesLook {
                let frames = BakedLookFrames(luts: luts, usesEngine: settings.value.usesFilmEngineLive)
                return OwnLogRecorder(maker: frames, settings: settings, storage: storage)
            }
            if plan.mode.source == .ownLogOpenGate {
                let frames = OwnLogFrames(calibrations: calibrations, record: settings.value.ownLog)
                return OwnLogRecorder(maker: frames, settings: settings, storage: storage)
            }
            if layout == .movieFile { return MovieFileRecorder(settings: settings, storage: storage) }
            return SampleRecorder(settings: settings, storage: storage)
        }
    }
}
