import CamCore
import SwiftUI

/// The looks and their sliders under a photo or a video in the library, with the same choices as in the camera.
/// It changes only the look it is given.
struct LookTray: View {
    let looks: [Look]
    /// As it is kept with the photo or take.
    let look: Look?
    /// A photo without any export. The first chip then says so.
    var keepsRAWOnly: (isOn: Bool, action: () -> Void)?
    /// `isFinal` false: a finger is still moving the slider.
    let change: (_ look: Look?, _ isFinal: Bool) -> Void

    /// What the finger has made of the look, until the kept one follows.
    @State private var draft: Look?
    @State private var showsSliders = false

    private var isOff: Bool { keepsRAWOnly?.isOn ?? false }
    private var shown: Look? { isOff ? nil : draft ?? look }

    var body: some View {
        VStack(spacing: 6) {
            if showsSliders, let shown { sliders(shown) }
            HStack(spacing: 8) {
                ScrollViewReader { reader in
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            if let keepsRAWOnly {
                                LookChip(name: "RAW only", isActive: isOff, action: keepsRAWOnly.action)
                            }
                            LookChip(name: "No look", isActive: !isOff && shown == nil) { change(nil, true) }
                            ForEach(LookGroup.list(looks)) { group in
                                if group.family != .effects { LookGroupLabel(group: group) }
                                ForEach(group.looks) { look in
                                    LookChip(name: look.name, isActive: shown?.id == look.id) { change(look, true) }.id(look.id)
                                }
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .onAppear { if let id = shown?.id { reader.scrollTo(id, anchor: .center) } }
                }
                PanelButton(icon: "slider.horizontal.3", label: "Grain, halation and more") {
                    // The sliders need something to work on.
                    if shown == nil, let plain = looks.first(where: { $0.id == Look.effectsOnlyID }) {
                        change(plain, true)
                        showsSliders = true
                    } else {
                        showsSliders.toggle()
                    }
                }
                .foregroundStyle(showsSliders ? .yellow : .white)
            }
        }
        .onChange(of: look) { draft = nil }
    }

    private func sliders(_ shown: Look) -> some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 270), spacing: 20)], spacing: 2) {
                ForEach(shown.usefulSliders.filter { keepsRAWOnly == nil || $0.worksForPhotos }, id: \.self) { slider in
                    LookSliderRow(slider: slider, value: Binding(
                        get: { (draft ?? shown)[slider] ?? 0 },
                        set: { value in
                            var changed = draft ?? shown
                            changed[slider] = value
                            draft = changed
                            change(changed, false)
                        }), onEnd: { if let kept = draft ?? look { change(kept, true) } })
                }
            }
        }
        .frame(maxHeight: 132)
        .scrollBounceBehavior(.basedOnSize)
    }
}
