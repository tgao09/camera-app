import CamCore
import SwiftUI

/// The guides in the drawer. It stays open, so the effect can be seen on the picture.
struct FramingRow: View {
    let model: AppModel

    var body: some View {
        if !model.screen.isPhoto {
            let guides = model.settings.framingGuides
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 12) {
                    Image(systemName: "crop").font(.system(size: 16)).frame(width: 24)
                    Text("Aspect ratio guides").font(.system(size: 16))
                }
                .frame(minHeight: 32)
                HStack(spacing: 6) {
                    ForEach(FramingGuide.choices, id: \.self) { guide in
                        ChoiceChip(title: guide.label, isOn: guides.contains(guide)) {
                            model.settings.framingGuides.toggle(guide)
                        }
                    }
                }
                if !guides.isEmpty {
                    Text("The file keeps the full picture. \(guides.main.label) is noted beside it.")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(.white)
            .padding(.vertical, 6)
        }
    }
}
