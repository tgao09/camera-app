import CamCore
import SwiftUI

/// Opens and closes the strip of looks, and shows which one is active.
struct LooksButton: View {
    let model: AppModel

    var body: some View {
        let title = model.screen.isPhoto ? "Looks" : "LUT"
        let name = model.looks.active?.name ?? "None"
        Button {
            model.looks.editedID = nil
            model.screen.panel = model.screen.panel == .looks ? nil : .looks
        } label: {
            VStack(spacing: 0) {
                Text(title).font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
                Text(name).font(.system(size: 14, weight: .medium))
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
        .accessibilityValue(name)
    }
}
