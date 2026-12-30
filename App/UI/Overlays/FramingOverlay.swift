import CamCore
import SwiftUI

/// The frames the shot is made for, on the picture that is recorded in full.
struct FramingOverlay: View {
    let model: AppModel
    let layout: MainLayout

    var body: some View {
        let guides = model.settings.framingGuides
        // Without a picture there is nothing to frame.
        if !guides.isEmpty, model.camera.snapshot.phase == .running,
           !model.screen.isPhoto || model.photo.canBeCropped {
            let isUpright = layout.picture.height > layout.picture.width
            FramingGuides(guides: guides, isUpright: isUpright)
                .placed(layout.picture)
                .accessibilityElement()
                .accessibilityLabel("Framing guides: " + guides.map { $0.label(isUpright: isUpright) }.joined(separator: " and "))
        }
    }
}

private struct FramingGuides: View {
    let guides: [FramingGuide]
    let isUpright: Bool

    var body: some View {
        Canvas { context, size in
            let picture = CGRect(origin: .zero, size: size)
            let frames = guides.map { $0.frame(in: picture, isUpright: isUpright) }
            // With two guides, only what is outside both is dimmed: the rest is used by at least one of them.
            var outside = context
            for frame in frames { outside.clip(to: Path(frame), options: .inverse) }
            outside.fill(Path(picture), with: .color(.black.opacity(0.45)))
            for frame in frames {
                context.stroke(Path(frame.insetBy(dx: 0.5, dy: 0.5)), with: .color(.white), lineWidth: 1)
            }
        }
    }
}
