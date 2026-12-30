import CamCore
import SwiftUI

/// The way to the calibration, in the drawer.
struct ZebraRows: View {
    let model: AppModel

    var body: some View {
        DrawerRow(model: model, title: "Calibrate zebras", icon: "scope",
                  value: model.calibration.zebraState(for: model), locksDuringTake: true) {
            model.screen.panel = nil
            model.calibration.open(model.camera.snapshot.stop.lens)
        }
    }
}

extension CalibrationModel {
    /// How far to trust the stripes, at the end of the drawer's line.
    func zebraState(for model: AppModel) -> String? {
        // The stripes of photo mode show where Apple's small live picture clips, not the sensor.
        if model.screen.isPhoto { return "Preview only" }
        return switch basis(for: model.camera.snapshot) {
        case .standard: "Not calibrated"
        case .estimated: "Estimated"
        case .measured: "Calibrated"
        case nil: nil
        }
    }
}
