import CamCore
import SwiftUI
import UIKit

/// The strip of looks in place of the dial. While a LUT is being changed, its settings take the place of the strip.
struct LooksPanel: View {
    let model: AppModel

    var body: some View {
        // Not a Group: that would call `onDisappear` when the strip gives way to the settings.
        VStack(spacing: 0) {
            if let edited = model.looks.edited {
                LUTSettings(model: model, record: edited)
            } else {
                strip
            }
        }
        .padding(8)
        .background(.black.opacity(0.5), in: .rect(cornerRadius: 16))
        .onDisappear { model.looks.editedID = nil }
    }

    private var strip: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !model.looks.luts.isEmpty {
                Text("Swipe up on your own LUT to rename, change or delete it.")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.leading, 4)
            }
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
                PanelButton(icon: "chevron.down", label: "Close the looks") { model.screen.panel = nil }
            }
        }
    }

    @ViewBuilder private func chip(_ look: Look) -> some View {
        let chip = LookChip(name: look.name, isActive: model.looks.active?.id == look.id) { model.looks.apply(look) }
        if model.looks.luts.contains(where: { $0.id == look.id }) {
            chip
                .gesture(SwipeUp { model.looks.edit(look) })
                .accessibilityAction(named: "Change") { model.looks.edit(look) }
        } else {
            chip
        }
    }
}

/// One look in a strip. The photo viewer uses it too.
struct LookChip: View {
    let name: String
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // The strip gives a button all the width it wants, so a long file name is cut here.
            Text(name.count > 28 ? "\(name.prefix(27))…" : name)
                .font(.system(size: 15, weight: isActive ? .semibold : .regular))
                .foregroundStyle(isActive ? .black : .white)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(minWidth: MainLayout.touch, minHeight: MainLayout.touch)
                .background(isActive ? Color.yellow : Color.white.opacity(0.15), in: .capsule)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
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

private struct PanelButton: View {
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

/// Name, input and delete for one imported LUT. The picture above shows a change of the input at once.
private struct LUTSettings: View {
    let model: AppModel
    let record: LUTRecord
    @State private var isRenaming = false
    @State private var isDeleting = false
    @State private var name = ""

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                PanelButton(icon: "chevron.left", label: "Back to the looks") { model.looks.editedID = nil }
                Text(record.name).font(.system(size: 16, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                Spacer(minLength: 8)
                PanelButton(icon: "pencil", label: "Rename") {
                    name = record.name
                    isRenaming = true
                }
                PanelButton(icon: "trash", label: "Delete") { isDeleting = true }
            }
            HStack(spacing: 12) {
                Text("Expects").font(.system(size: 14)).foregroundStyle(.white.opacity(0.7))
                Picker("Expects", selection: input) {
                    ForEach([CubeInput.appleLog2, .appleLog, .rec709], id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            .padding(.horizontal, 8)
            .frame(minHeight: MainLayout.touch)
        }
        .alert("Rename the LUT", isPresented: $isRenaming) {
            TextField("Name", text: $name)
            Button("Rename") { Task { await model.looks.rename(record, to: name) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete “\(record.name)”?", isPresented: $isDeleting) {
            Button("Delete", role: .destructive) { Task { await model.looks.delete(record) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Takes and photos stay as they are, but new copies with this LUT can't be made.")
        }
    }

    private var input: Binding<CubeInput> {
        Binding { record.input } set: { new in Task { await model.looks.setInput(record, to: new) } }
    }
}
