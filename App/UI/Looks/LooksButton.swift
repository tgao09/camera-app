import CamCore
import SwiftUI

/// Opens and closes the strip of looks. Yellow while a look is active.
struct LooksButton: View {
    let model: AppModel

    var body: some View {
        let baked = model.takes.bakedLook
        // In video the look is only seen, never recorded, unless "Record the look" is on.
        let title = model.screen.isPhoto ? "Look" : model.takes.bakesLook ? "Recorded look" : "Preview look"
        let name = (baked ?? model.looks.active)?.name ?? "None"
        let isChanged = (baked ?? model.looks.active).map(model.looks.isChanged) ?? false
        Button {
            guard model.takes.bakedLook == nil else {
                return model.banner.show(TakesModel.bakedLookStays)
            }
            model.screen.panel = model.screen.panel == nil ? .looks : nil
        } label: {
            GlassIcon(icon: "camera.filters", isOn: model.looks.active != nil)
                .overlay(alignment: .topTrailing) { if isChanged { ChangedDot().foregroundStyle(.yellow).padding(9) } }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isChanged ? "\(name), changed" : name)
    }
}
