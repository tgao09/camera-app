import CamCore
import SwiftUI

/// Opens and closes the strip of looks, and shows which one is active.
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
            VStack(spacing: 0) {
                Text(title).font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
                HStack(spacing: 4) {
                    Text(name).font(.system(size: 14, weight: .medium))
                    if isChanged { ChangedDot() }
                }
                .foregroundStyle(model.looks.active == nil ? .white : .yellow)
            }
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(width: MainLayout.columnWidth, height: MainLayout.touch)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .controlBacking(true)       // can't be seen on the black side bars
        .accessibilityLabel(title)
        .accessibilityValue(isChanged ? "\(name), changed" : name)
    }
}
