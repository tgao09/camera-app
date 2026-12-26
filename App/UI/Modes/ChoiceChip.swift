import CamCore
import SwiftUI

/// One of a few short choices in a line, such as a frame rate or a framing guide.
struct ChoiceChip: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: isOn ? .semibold : .regular))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(isOn ? .black : .white)
                .frame(maxWidth: .infinity, minHeight: MainLayout.touch)
                .background(isOn ? Color.yellow : Color.white.opacity(0.15), in: .rect(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
