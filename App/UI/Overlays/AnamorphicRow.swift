import CamCore
import SwiftUI

/// The anamorphic lens in the drawer. It stays open, so the effect can be seen on the picture.
struct AnamorphicRow: View {
    let model: AppModel

    var body: some View {
        if !model.screen.isPhoto {
            let isLocked = model.screen.isTakeRunning
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.left.and.right").font(.system(size: 16)).frame(width: 24)
                    Text("Anamorphic lens").font(.system(size: 16))
                }
                .frame(minHeight: 32)
                HStack(spacing: 6) {
                    chip("Off", factor: 1)
                    ForEach(Anamorphic.choices, id: \.self) { chip(Anamorphic.label($0), factor: $0) }
                }
                .opacity(isLocked ? 0.35 : 1)
                if model.scopes.desqueeze != 1 {
                    Text(model.takes.bakesLook ? "The take is recorded stretched, because its look goes into the file."
                         : "The take stays as the lens squeezes it. The screen and finished copies stretch it.")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(.white)
            .padding(.vertical, 6)
        }
    }

    private func chip(_ title: String, factor: Double) -> some View {
        ChoiceChip(title: title, isOn: model.scopes.desqueeze == factor) {
            // The factor was noted when the take began.
            guard !model.screen.isTakeRunning else { return model.banner.show("The lens can't change during a take.") }
            model.scopes.desqueeze = factor
        }
    }
}
