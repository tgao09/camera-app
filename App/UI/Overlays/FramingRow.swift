import CamCore
import SwiftUI

/// The guides in the drawer. It stays open, so the effect can be seen on the picture.
struct FramingRow: View {
    let model: AppModel

    var body: some View {
        // Apple's own HEIF is a finished file, which the app doesn't crop.
        if !model.screen.isPhoto || model.photo.canBeCropped {
            let guides = model.settings.framingGuides, isUpright = model.turner.turn.isUpright
            DrawerMenu(title: "Aspect ratio guides", icon: "crop",
                       value: guides.isEmpty ? "Off" : guides.map { $0.label(isUpright: isUpright) }.joined(separator: ", "),
                       note: note(guides, isUpright: isUpright)) {
                ForEach(FramingGuide.choices, id: \.self) { guide in
                    Toggle(guide.label(isUpright: isUpright), isOn: Binding { guides.contains(guide) } set: { _ in
                        model.settings.framingGuides.toggle(guide)
                    })
                }
                .menuActionDismissBehavior(.disabled)       // two can be on
            }
        }
    }

    private func note(_ guides: [FramingGuide], isUpright: Bool) -> String? {
        guard !guides.isEmpty else { return nil }
        let main = guides.main.label(isUpright: isUpright)
        return model.screen.isPhoto ? "The RAW file keeps the full picture. Exports are cropped to \(main)."
            : "The file keeps the full picture. \(main) is noted beside it."
    }
}
