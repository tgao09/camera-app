import CamCore
import SwiftUI

/// The looks and their sliders under a photo or a video in the library, with the same choices as in the camera.
/// It changes only the look it is given, and which looks are in the bar.
struct LookTray: View {
    let looks: LooksModel
    /// As it is kept with the photo or take.
    let look: Look?
    /// A photo without any export. The first chip then says so.
    var keepsRAWOnly: (isOn: Bool, action: () -> Void)?
    /// `isFinal` false: a finger is still moving the slider.
    let change: (_ look: Look?, _ isFinal: Bool) -> Void

    /// What the finger has made of the look, until the kept one follows.
    @State private var draft: Look?
    @State private var showsSliders = false
    @State private var showsFridge = false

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
                            ForEach(looks.looks(with: look)) { look in
                                LookChip(name: look.name, isActive: shown?.id == look.id) { change(look, true) }.id(look.id)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .onAppear { if let id = shown?.id { reader.scrollTo(id, anchor: .center) } }
                    // It may have come from the fridge, and stand where nobody looks.
                    .onChange(of: look?.id) { _, id in
                        if let id { withAnimation { reader.scrollTo(id, anchor: .center) } }
                    }
                }
                PanelButton(icon: LookFridge.icon, label: LookFridge.title) { showsFridge = true }
                PanelButton(icon: "slider.horizontal.3", label: "Grain, halation and more") {
                    // The sliders need something to work on.
                    if shown == nil, let plain = looks.current(Look.effectsOnlyID) {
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
        .sheet(isPresented: $showsFridge) {
            NavigationStack {
                LookFridge(looks: looks, current: shown) { look in
                    change(look, true)
                    showsFridge = false
                }
                .narrowForm()
                .tint(.yellow)
                .navigationTitle(LookFridge.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { showsFridge = false } }
                }
            }
            .preferredColorScheme(.dark)
        }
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
