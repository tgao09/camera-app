import CamCore
import SwiftUI

/// Iris, shutter, ISO, focus and white balance in one row. White with an `A` is auto, yellow is manual.
struct ValuePill: View {
    let dial: DialModel

    var body: some View {
        HStack(spacing: 2) {
            ForEach(DialControl.allCases, id: \.self) { ValueCell(dial: dial, control: $0) }
        }
        .padding(.horizontal, 4)
        .background(.black.opacity(0.35), in: .capsule)
    }
}

private struct ValueCell: View {
    let dial: DialModel
    let control: DialControl

    var body: some View {
        let isAuto = dial.isAuto(control)
        let isAvailable = dial.unavailableReason(control) == nil
        let isOwner = dial.owner == control
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            // A value that can't move is neither auto nor manual.
            if isAuto && isAvailable { Text("A").font(.system(size: 13, weight: .bold)) }
            Text(dial.text(control)).font(.system(size: 16, weight: .medium))
        }
        .foregroundStyle(isAuto || !isAvailable ? .white : .yellow)
        .opacity(isAvailable ? 1 : 0.4)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 10)
        .frame(minWidth: 52, minHeight: 32)
        .background(.white.opacity(isOwner ? 0.25 : 0), in: .capsule)
        .phaseAnimator([false, true], trigger: dial.flashes[control, default: 0]) { content, isLit in
            content.background(.yellow.opacity(isLit ? 0.6 : 0), in: .capsule)
        } animation: { isLit in
            .easeInOut(duration: isLit ? 0.12 : 0.5)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .onTapGesture { dial.tap(control) }
        .onLongPressGesture(minimumDuration: 0.4) {
            // A slow tap on the others is still a tap.
            if control == .shutter { dial.switchShutterLabel() } else { dial.tap(control) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(control.name)
        .accessibilityValue(dial.text(control) + (isAvailable ? isAuto ? ", auto" : ", manual" : ""))
        .accessibilityHint(dial.unavailableReason(control) ?? "")
        .accessibilityAddTraits(isOwner ? [.isButton, .isSelected] : .isButton)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: dial.adjust(control, by: 1)
            case .decrement: dial.adjust(control, by: -1)
            @unknown default: break
            }
        }
        .accessibilityAction { dial.tap(control) }
        .accessibilityAction(named: isAuto ? "Set by hand" : "Set to auto") { dial.toggleAuto(control) }
        .accessibilityActions {
            if control == .shutter {
                Button(dial.shutterShowsAngle ? "Show time" : "Show angle") { dial.switchShutterLabel() }
            }
        }
    }
}
