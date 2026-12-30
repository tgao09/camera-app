import CamCore
import SwiftUI

/// Grid, histogram and the legend of the false colors, over the picture or beside it.
struct ScopesOverlay: View {
    let model: AppModel
    let layout: MainLayout

    var body: some View {
        ZStack {
            if model.scopes.showsGrid {
                GridOverlay(level: model.scopes.level).placed(layout.picture)
            }
            if hasLiveFrames {
                if model.scopes.showsFalseColour {
                    FalseColourLegend(isPhoto: model.screen.isPhoto)
                        .placed(layout.legend, alignment: .topLeading)
                }
                if model.scopes.showsHistogram {
                    HistogramView(reading: reading, clipStops: clipStops, isOverPicture: layout.isOverPicture(layout.histogram))
                        .placed(layout.histogram)
                }
            }
        }
    }

    /// Without frames an old histogram would look like a new one, and a card needs the place.
    private var hasLiveFrames: Bool {
        let snapshot = model.camera.snapshot
        return snapshot.phase == .running && snapshot.layout != .movieFile && CameraNotice(snapshot) == nil
    }

    /// Right after a switch between video and photo, the last one still belongs to the other mode.
    private var reading: HistogramReading? {
        guard let newest = model.scopes.histogram,
              (newest.kind == .photoPreview) == model.screen.isPhoto else { return nil }
        return newest
    }

    /// Where the first channel clips. nil for the preview of a photo: that is Apple's finished picture, and the
    /// measured clip point doesn't belong to it.
    private var clipStops: Double? {
        guard let reading, reading.kind != .photoPreview else { return nil }
        let calibration = model.calibration.calibration(for: reading.lens)
        return [calibration.red, calibration.green, calibration.blue]
            .map { StopAxis.stops(ofCode: $0.code(iso: reading.clipISO)) }.min()
    }
}
