import CamCore
import SwiftUI

/// Grid, histogram and the legend of the false colors, over the picture.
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
                    FalseColourLegend(isPhoto: model.screen.isPhoto).placed(layout.legend, alignment: .topLeading)
                }
                if model.scopes.showsHistogram {
                    HistogramView(reading: model.scopes.histogram, clipStops: clipStops).placed(layout.histogram)
                }
            }
        }
    }

    /// Without frames an old histogram would look like a new one, and a card needs the place.
    private var hasLiveFrames: Bool {
        let snapshot = model.camera.snapshot
        return snapshot.phase == .running && snapshot.layout != .movieFile && CameraNotice(snapshot) == nil
    }

    /// Where the first channel clips. nil for the preview of a photo: that is Apple's finished picture, and the
    /// measured clip point doesn't belong to it.
    private var clipStops: Double? {
        guard let reading = model.scopes.histogram, reading.kind != .photoPreview else { return nil }
        let calibration = model.calibration.calibration(for: reading.lens)
        return [calibration.red, calibration.green, calibration.blue]
            .map { StopAxis.stops(ofCode: $0.code(iso: reading.clipISO)) }.min()
    }
}
