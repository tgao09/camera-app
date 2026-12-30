import CamCore
import SwiftUI

extension View {
    /// Puts the view into one of the rectangles of `MainLayout`. The parent must fill the screen.
    func placed(_ rect: CGRect, alignment: Alignment = .center) -> some View {
        frame(width: rect.width, height: rect.height, alignment: alignment)
            .position(x: rect.midX, y: rect.midY)
    }

    /// Liquid Glass behind a group of controls or a line of text, a little dark, because white text has to stay legible
    /// in front of a bright sky. Never put one glass on another: what is picked inside
    /// a glass gets `selection(_:in:)`.
    func glassBacking(in shape: some Shape) -> some View { glassEffect(.regular.tint(.black.opacity(0.3)), in: shape) }

    /// The same behind a single button, which then answers to the finger.
    func glassButton(in shape: some Shape) -> some View {
        glassEffect(.regular.tint(.black.opacity(0.3)).interactive(), in: shape)
    }

    /// For panels and cards with more to read. Darker, so that text stays legible over a bright picture.
    func glassPanel(radius: Double = 26) -> some View {
        glassEffect(.regular.tint(.black.opacity(0.55)), in: .rect(cornerRadius: radius))
    }

    /// The light spot behind the active choice inside a glass.
    func selection(_ isActive: Bool, in shape: some Shape) -> some View {
        background(.white.opacity(isActive ? 0.18 : 0), in: shape)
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

/// A round glass button with a symbol, such as the ones around the shutter.
struct GlassIconButton: View {
    let icon: String
    let label: String
    var isOn = false
    let action: () -> Void

    var body: some View {
        Button(action: action) { GlassIcon(icon: icon, isOn: isOn) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
    }
}

/// Only the look of it, for menus and share links.
struct GlassIcon: View {
    let icon: String
    var isOn = false

    var body: some View {
        Image(systemName: icon)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(isOn ? .yellow : .white)
            .frame(width: MainLayout.touch, height: MainLayout.touch)
            .contentShape(Circle())
            .glassButton(in: Circle())
    }
}

extension View {
    /// Keeps the lines of a form together on a wide screen, instead of a name at one end and its value at the other.
    func narrowForm() -> some View { modifier(NarrowForm()) }
}

private struct NarrowForm: ViewModifier {
    func body(content: Content) -> some View {
        GeometryReader { geometry in
            content.contentMargins(.horizontal, max(16, (geometry.size.width - 560) / 2), for: .scrollContent)
        }
    }
}
