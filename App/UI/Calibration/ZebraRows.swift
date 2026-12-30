import CamCore
import SwiftUI

/// The way to the calibration, in the drawer.
struct ZebraRows: View {
    let model: AppModel

    var body: some View {
        DrawerRow(model: model, title: "Calibrate zebras", icon: "scope", locksDuringTake: true) {
            model.screen.panel = nil
            model.calibration.open(model.camera.snapshot.stop.lens)
        }
    }
}

extension CalibrationModel {
    /// The small label on the picture that says when not to trust the stripes fully.
    func zebraLabel(for model: AppModel) -> String? {
        guard model.scopes.showsZebras, !model.scopes.showsFalseColour, !isOpen else { return nil }
        return switch basis(for: model.camera.snapshot) {
        case .standard: "Zebras uncalibrated"
        case .estimated: "Zebras estimated"
        case .measured, nil: nil
        }
    }
}
