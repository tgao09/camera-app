import CamCore
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// A scale that moves under a fixed mark in the middle.
struct TickDial: View {
    static let height = 52.0
    let dial: DialModel
    let scale: DialScale

    var body: some View {
        let position = dial.position
        let labels = scale.entries.map { dial.label(of: $0) }
        let labelled = Set(scale.labelledIndices(first: dial.preferredLabel, labels: labels) { Double($0.count) * 8 })
        Canvas { context, size in
            draw(in: &context, size: size, position: position, labels: labels, labelled: labelled)
        }
        .frame(maxWidth: 420)
        .frame(height: Self.height)
        .mask {
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                   .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                           startPoint: .leading, endPoint: .trailing)
        }
        .overlay {
            Capsule().fill(.yellow).frame(width: 3, height: 26).frame(maxHeight: .infinity, alignment: .top)
        }
        .background(.black.opacity(0.35), in: .rect(cornerRadius: 14))
        .contentShape(Rectangle())
        .gesture(DialPan(dial: dial))
        .onDisappear { dial.dialDisappeared() }
        .sensoryFeedback(trigger: dial.tick) { _, tick in
            tick.isMajor ? .impact(weight: .medium) : .impact(weight: .light, intensity: 0.6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(dial.dialName) dial")
        .accessibilityValue(dial.dialText)
        .accessibilityAdjustableAction { direction in
            guard let owner = dial.owner else { return }
            switch direction {
            case .increment: dial.adjust(owner, by: 1)
            case .decrement: dial.adjust(owner, by: -1)
            @unknown default: break
            }
        }
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, position: Double,
                      labels: [String], labelled: Set<Int>) {
        for index in scale.entries.indices {
            let x = size.width / 2 + (Double(index) - position) * DialMotion.pointsPerEntry
            // A label reaches past its tick, so it may still show when the tick has left.
            guard x > -40, x < size.width + 40 else { continue }
            let isMajor = scale.entries[index].isMajor
            let tick = CGRect(x: x - 0.75, y: 4, width: 1.5, height: isMajor ? 18 : 10)
            context.fill(Path(tick), with: .color(.white.opacity(isMajor ? 0.9 : 0.5)))
            guard labelled.contains(index) else { continue }
            let text = Text(labels[index]).font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(.white)
            context.draw(text, at: CGPoint(x: x, y: 30), anchor: .top)
        }
    }
}

/// Also tells when a finger lands, which stops a running dial before the finger has moved.
private final class TouchPan: UIPanGestureRecognizer {
    var onTouch: (() -> Void)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        onTouch?()
    }
}

/// One finger turns the dial, two turn it slowly. SwiftUI's own drag doesn't tell how many fingers there are.
private struct DialPan: UIGestureRecognizerRepresentable {
    let dial: DialModel

    func makeUIGestureRecognizer(context: Context) -> TouchPan {
        let pan = TouchPan()
        let dial = dial
        pan.onTouch = { dial.stopGlide() }
        pan.maximumNumberOfTouches = 2
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: TouchPan, context: Context) {
        switch pan.state {
        case .began:
            // Without the distance iOS needs to recognise a drag, or the scale would jump.
            pan.setTranslation(.zero, in: pan.view)
            dial.beginDrag()
        case .changed:
            dial.drag(by: pan.translation(in: pan.view).x, isFine: pan.numberOfTouches > 1)
            pan.setTranslation(.zero, in: pan.view)
        case .ended:
            dial.endDrag(velocity: pan.velocity(in: pan.view).x)
        case .cancelled, .failed:
            dial.endDrag(velocity: 0)
        default:
            break
        }
    }
}
