import CamCore
import SwiftUI

extension View {
    /// Puts the view into one of the rectangles of `MainLayout`. The parent must fill the screen.
    func placed(_ rect: CGRect, alignment: Alignment = .center) -> some View {
        frame(width: rect.width, height: rect.height, alignment: alignment)
            .position(x: rect.midX, y: rect.midY)
    }

    /// 35% black behind controls that sit on the picture, nothing in the black side bars.
    func controlBacking(_ isOverPicture: Bool, radius: Double = 22) -> some View {
        background(.black.opacity(isOverPicture ? 0.35 : 0), in: .rect(cornerRadius: radius))
    }

    /// For buttons that work on live frames: looks, zebras, false color, histogram.
    /// With the basic preview they are dimmed, and a tap says why.
    func needsLiveFrames(_ model: AppModel) -> some View { modifier(NeedsLiveFrames(model: model)) }
}

private struct NeedsLiveFrames: ViewModifier {
    let model: AppModel

    func body(content: Content) -> some View {
        let isOff = model.camera.snapshot.layout == .movieFile
        content
            .disabled(isOff)
            .opacity(isOff ? 0.35 : 1)
            .overlay {
                if isOff {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { model.screen.explainBasicPreview() }
                        .accessibilityLabel("Not available with the basic preview")
                }
            }
    }
}

/// True while nobody has filled this place in `MainSlots`, so that no button leads to an empty screen.
@MainActor func isEmptySlot<Content: View>(_ content: Content) -> Bool { Content.self == EmptyView.self }
