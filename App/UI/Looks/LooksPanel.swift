import CamCore
import SwiftUI
import UIKit

/// The strip of looks in place of the dial.
struct LooksPanel: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        LookChip(name: "None", isActive: model.looks.active == nil) { model.looks.apply(nil) }
                            .id("")
                        ForEach(model.looks.looks) { look in chip(look).id(look.id) }
                        Button { model.looks.isPickingFiles = true } label: {
                            Label("Import", systemImage: "plus")
                                .font(.system(size: 15))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .frame(height: MainLayout.touch)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .scrollIndicators(.hidden)
                .onAppear { reader.scrollTo(model.looks.active?.id ?? "", anchor: .center) }
            }
            PanelButton(icon: "slider.horizontal.3", label: "Change this look") { model.screen.panel = .lookEditor }
                .disabled(model.looks.active == nil)
                .opacity(model.looks.active == nil ? 0.35 : 1)
            PanelButton(icon: "chevron.down", label: "Close the looks") { model.screen.panel = nil }
        }
        .padding(8)
        .background(.black.opacity(0.5), in: .rect(cornerRadius: 16))
    }

    /// Swiping up is a shortcut to the sliders.
    private func chip(_ look: Look) -> some View {
        LookChip(name: look.name, isActive: model.looks.active?.id == look.id, isChanged: model.looks.isChanged(look)) {
            model.looks.apply(look)
        }
        .gesture(SwipeUp { edit(look) })
        .accessibilityAction(named: "Change") { edit(look) }
    }

    private func edit(_ look: Look) {
        model.looks.apply(look)
        model.screen.panel = .lookEditor
    }
}

/// One look in a strip. The photo viewer uses it too.
struct LookChip: View {
    let name: String
    let isActive: Bool
    /// Its sliders were moved and not saved.
    var isChanged = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                // The strip gives a button all the width it wants, so a long file name is cut here.
                Text(name.count > 28 ? "\(name.prefix(27))…" : name)
                    .font(.system(size: 15, weight: isActive ? .semibold : .regular))
                    .lineLimit(1)
                if isChanged { ChangedDot() }
            }
            .foregroundStyle(isActive ? .black : .white)
            .padding(.horizontal, 14)
            .frame(minWidth: MainLayout.touch, minHeight: MainLayout.touch)
            .background(isActive ? Color.yellow : Color.white.opacity(0.15), in: .capsule)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isChanged ? "\(name), changed" : name)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// Behind the name of a look with moved sliders, in the color of the name.
struct ChangedDot: View {
    var body: some View { Circle().frame(width: 6, height: 6).accessibilityHidden(true) }
}

/// UIKit's recognizer, because a SwiftUI drag on the buttons would stop the strip from scrolling.
private struct SwipeUp: UIGestureRecognizerRepresentable {
    let action: () -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UISwipeGestureRecognizer {
        let recognizer = UISwipeGestureRecognizer()
        recognizer.direction = .up
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UISwipeGestureRecognizer, context: Context) { action() }
}

struct PanelButton: View {
    let icon: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: MainLayout.touch, height: MainLayout.touch)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
