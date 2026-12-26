import CamCore
import SwiftUI

/// One wide slider. The finger may land anywhere: the value moves by as much as the finger does, so it never jumps.
/// A double tap goes back to what the look has by itself.
struct LookSliderBar: View {
    private static let knob = 24.0

    let looks: LooksModel
    let slider: LookSlider
    /// The value when the finger came down. nil = no finger.
    @State private var start: Double?
    /// Goes back to false when the system cancels the drag, too.
    @GestureState private var isDragging = false

    var body: some View {
        let value = looks.value(of: slider), usual = looks.usualValue(of: slider)
        GeometryReader { geometry in
            let travel = max(1, Double(geometry.size.width) - Self.knob)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3)).frame(height: 4)
                // Marks the place a double tap goes to.
                Capsule().fill(.white).frame(width: 2, height: 14)
                    .offset(x: Self.knob / 2 - 1 + part(usual) * travel)
                Circle().fill(value == usual ? Color.white : Color.yellow)
                    .frame(width: Self.knob, height: Self.knob)
                    .offset(x: part(value) * travel)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
            .gesture(drag(travel: travel))
            .simultaneousGesture(TapGesture(count: 2).onEnded { looks.reset(slider) })
        }
        .frame(height: MainLayout.touch)
        .padding(.horizontal, 6)
        .onChange(of: isDragging) { _, isDragging in
            guard !isDragging else { return }
            start = nil
            looks.endMove()
        }
        .onDisappear { looks.endMove() }
        .sensoryFeedback(.selection, trigger: value == usual) { _, isUsual in isUsual && start != nil }
        .accessibilityElement()
        .accessibilityLabel(slider.title)
        .accessibilityValue(slider.text(value))
        .accessibilityAction(named: "Reset") { looks.reset(slider) }
        .accessibilityAdjustableAction { direction in
            let step = slider.isInStops ? 0.2 : 0.1
            switch direction {
            case .increment: looks.move(slider, to: value + step)
            case .decrement: looks.move(slider, to: value - step)
            @unknown default: break
            }
            looks.endMove()
        }
    }

    /// 0 at the left end, 1 at the right.
    private func part(_ value: Double) -> Double {
        (value - slider.range.lowerBound) / (slider.range.upperBound - slider.range.lowerBound)
    }

    private func drag(travel: Double) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { gesture in
                let from = start ?? looks.value(of: slider)
                start = from
                let moved = Double(gesture.translation.width) / travel * (slider.range.upperBound - slider.range.lowerBound)
                looks.move(slider, to: from + moved)
            }
            .updating($isDragging) { _, isDragging, _ in isDragging = true }
    }
}
