import CamCore
import SwiftUI

/// The sliders of the active look, in place of the dial: its name and buttons, one chip per slider, and the slider that
/// was picked. Three rows of 44 points, because the place is 140 high.
struct LookEditor: View {
    let model: AppModel
    @State private var picked = LookSlider.exposure

    var body: some View {
        // Not a Group: that would call `onDisappear` for every change of the look.
        VStack(spacing: 0) {
            if let look = model.looks.active {
                LookEditorHeader(model: model, look: look)
                chips(look)
                // A new bar for each slider, so a finger that is still down can't carry its value over to the next one.
                LookSliderBar(looks: model.looks, slider: slider(of: look)).id("\(look.id)/\(slider(of: look))")
            } else {
                // The Camera Control can switch the look off meanwhile.
                LooksPanel(model: model)
            }
        }
        .padding(.vertical, model.looks.active == nil ? 0 : 4)
        .padding(.horizontal, model.looks.active == nil ? 0 : 8)
        .background(.black.opacity(model.looks.active == nil ? 0 : 0.5), in: .rect(cornerRadius: 16))
        .modifier(LookPrompts(looks: model.looks))
        // The strip works as usual from here, and a waiting question about a LUT can come.
        .onChange(of: model.looks.active == nil) { _, isNone in
            if isNone, model.screen.panel == .lookEditor { model.screen.panel = .looks }
        }
        .onDisappear {
            model.looks.endMove()
            model.looks.prompt = nil
        }
    }

    private func slider(of look: Look) -> LookSlider {
        shown(look).contains(picked) ? picked : .exposure
    }

    /// Without those that would do nothing now.
    private func shown(_ look: Look) -> [LookSlider] {
        let hasFlares = model.looks.value(of: .anamorphic) > 0, isTinted = model.looks.value(of: .flareTint) > 0
        return look.sliders.filter {
            (!model.screen.isPhoto || $0.worksForPhotos) && (!$0.isForFlares || hasFlares && ($0 == .flareTint || isTinted))
        }
    }

    private func chips(_ look: Look) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 4) {
                ForEach(shown(look), id: \.self) { slider in
                    let value = model.looks.value(of: slider), isPicked = slider == self.slider(of: look)
                    Button {
                        picked = slider
                        // Or it would look broken.
                        if slider == .gateWeave { model.banner.show("Gate weave only shows in exported video.") }
                    } label: {
                        VStack(spacing: 0) {
                            Text(slider.title).font(.system(size: 13, weight: isPicked ? .semibold : .regular))
                            Text(slider.text(value)).font(.system(size: 13)).monospacedDigit()
                                .foregroundStyle(value == model.looks.usualValue(of: slider) ? Color.white.opacity(0.7) : Color.yellow)
                        }
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(minWidth: 60, minHeight: MainLayout.touch)
                        .background(.white.opacity(isPicked ? 0.2 : 0), in: .rect(cornerRadius: 10))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(slider.title)
                    .accessibilityValue(slider.text(value))
                    .accessibilityAddTraits(isPicked ? .isSelected : [])
                    // Films shot with such lenses are this wide, so the frame is one tap away.
                    if slider == .anamorphic, value > 0 {
                        ChoiceChip(title: FramingGuide.r239.label, isOn: model.settings.framingGuides.contains(.r239)) {
                            model.settings.framingGuides.toggle(.r239)
                        }
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
    }
}

private struct LookEditorHeader: View {
    let model: AppModel
    let look: Look

    var body: some View {
        let looks = model.looks, isChanged = looks.isChanged(look)
        HStack(spacing: 4) {
            PanelButton(icon: "chevron.left", label: "Back to the looks") { model.screen.panel = .looks }
            HStack(spacing: 5) {
                Text(look.name).font(.system(size: 16, weight: .medium)).lineLimit(1)
                if isChanged { ChangedDot() }
            }
            .foregroundStyle(.white)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isChanged ? "\(look.name), changed" : look.name)
            Spacer(minLength: 4)
            if isChanged {
                button("Reset") { looks.resetAll() }
                button("Save as new") { looks.prompt = .init(kind: .saveAsNew, look: look) }
            }
            if looks.isOwn(look) { menu(isChanged: isChanged) }
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.yellow)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(minHeight: MainLayout.touch)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Only for looks that tony made or imported.
    private func menu(isChanged: Bool) -> some View {
        Menu {
            if isChanged, model.looks.isSaved(look) {
                Button("Save changes", systemImage: "checkmark") { Task { await model.looks.saveChanges(of: look) } }
            }
            if let record = model.looks.record(of: look) {
                Picker("Expects", selection: input(of: record)) {
                    ForEach([CubeInput.appleLog2, .appleLog, .rec709], id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
            }
            Button("Rename", systemImage: "pencil") { model.looks.prompt = .init(kind: .rename, look: look) }
            Button("Delete", systemImage: "trash", role: .destructive) { model.looks.prompt = .init(kind: .delete, look: look) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: MainLayout.touch, height: MainLayout.touch)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("More")
    }

    private func input(of record: LUTRecord) -> Binding<CubeInput> {
        Binding { record.input } set: { new in Task { await model.looks.setInput(record, to: new) } }
    }
}

/// The questions of the editor.
private struct LookPrompts: ViewModifier {
    let looks: LooksModel
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: looks.prompt) { _, prompt in
                guard let prompt else { return }
                name = prompt.kind == .rename ? prompt.look.name : looks.suggestedName(for: prompt.look)
            }
            // Each on a view of its own: two of these on one view can get in each other's way.
            .background {
                Color.clear.alert("Save as a new look", isPresented: isAsking(.saveAsNew), presenting: looks.prompt?.look) { look in
                    TextField("Name", text: $name)
                    Button("Save") { Task { await looks.saveAsNew(look, name: name) } }
                    Button("Cancel", role: .cancel) {}
                }
            }
            .background {
                Color.clear.alert("Rename", isPresented: isAsking(.rename), presenting: looks.prompt?.look) { look in
                    TextField("Name", text: $name)
                    Button("Rename") { Task { await looks.rename(look, to: name) } }
                    Button("Cancel", role: .cancel) {}
                }
            }
            .background {
                Color.clear.alert("Delete “\(looks.prompt?.look.name ?? "")”?", isPresented: isAsking(.delete),
                                  presenting: looks.prompt?.look) { look in
                    Button("Delete", role: .destructive) { Task { await looks.delete(look) } }
                    Button("Cancel", role: .cancel) {}
                } message: { look in
                    Text(looks.record(of: look) == nil ? "Takes and photos stay as they are."
                        : "Takes and photos stay as they are, but new copies with this LUT can't be made.")
                }
            }
    }

    private func isAsking(_ kind: LooksModel.Prompt.Kind) -> Binding<Bool> {
        Binding { looks.prompt?.kind == kind } set: { if !$0, looks.prompt?.kind == kind { looks.prompt = nil } }
    }
}
