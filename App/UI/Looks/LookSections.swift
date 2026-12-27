import CamCore
import SwiftUI

/// A look and all of its sliders in a form. It changes only the value it is given, not the looks of the camera.
struct LookSections: View {
    let looks: [Look]
    @Binding var look: Look?
    /// Shows a line for no look at all.
    var offersNone = false

    var body: some View {
        Section {
            Picker("Look", selection: id) {
                if offersNone { Text("No look").tag("") }
                ForEach(LookGroup.list(looks)) { group in
                    Section(group.family.title) { ForEach(group.looks) { Text($0.name).tag($0.id) } }
                }
            }
        }
        if let look {
            Section("\(look.name), \(look.family.title.lowercased())") {
                ForEach(look.usefulSliders, id: \.self) { slider in
                    LookSliderRow(slider: slider, value: Binding(get: { self.look?[slider] ?? 0 }, set: { self.look?[slider] = $0 }))
                }
            }
        }
    }

    private var id: Binding<String> {
        Binding(get: { look?.id ?? "" }, set: { id in look = looks.first { $0.id == id } })
    }
}

/// "Halation   50" over a slider.
struct LookSliderRow: View {
    let slider: LookSlider
    @Binding var value: Double
    /// The finger lifted.
    var onEnd: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            Text(slider.title).font(.system(size: 15)).frame(width: 96, alignment: .leading)
            Slider(value: Binding(get: { value }, set: { value = slider.rounded($0) }), in: slider.range) { isMoving in
                if !isMoving { onEnd() }
            }
            .tint(.yellow)
            .accessibilityLabel(slider.title)
            Text(slider.text(value)).font(.system(size: 15)).monospacedDigit()
                .frame(width: slider == .flareHue ? 66 : 44, alignment: .trailing)
        }
    }
}
