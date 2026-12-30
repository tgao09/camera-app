import CamCore
import SwiftUI

/// What the bottom shows until the values are needed: *Auto*, or only the ones set by hand. A tap brings all five.
struct ValueSummary: View {
    let dial: DialModel

    var body: some View {
        let manual = DialControl.allCases.filter { !dial.isAuto($0) && dial.unavailableReason($0) == nil }
        Button { dial.showsAll = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "dial.low").font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
                if manual.isEmpty {
                    Text("Auto").foregroundStyle(.white)
                } else {
                    ForEach(manual, id: \.self) { Text(dial.text($0)).foregroundStyle(.yellow) }
                }
            }
            .font(.system(size: 14, weight: .medium))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .glassButton(in: Capsule())
            .frame(height: MainLayout.touch)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Exposure, focus and white balance")
        .accessibilityValue(manual.isEmpty ? "Auto" : manual.map { "\($0.name) \(dial.text($0))" }.joined(separator: ", "))
    }
}

/// Iris, shutter, ISO, focus and white balance in one row. White with an `A` is auto, yellow is manual.
struct ValuePill: View {
    let dial: DialModel

    var body: some View {
        // Upright, long values such as a slow shutter and a color temperature need the smaller one.
        ViewThatFits(in: .horizontal) {
            row(size: 16, padding: 10)
            row(size: 14, padding: 6)
            row(size: 13, padding: 3)
        }
        .glassBacking(in: Capsule())
    }

    private func row(size: Double, padding: Double) -> some View {
        HStack(spacing: 2) {
            ForEach(DialControl.allCases, id: \.self) { ValueCell(dial: dial, control: $0, size: size, padding: padding) }
            Button { dial.close() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: 32, height: MainLayout.touch)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide the values")
        }
        .padding(.horizontal, 6)
    }
}

private struct ValueCell: View {
    let dial: DialModel
    let control: DialControl
    let size: Double
    let padding: Double

    var body: some View {
        let isAuto = dial.isAuto(control)
        let isAvailable = dial.unavailableReason(control) == nil
        let isOwner = dial.owner == control
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            // A value that can't move is neither auto nor manual.
            if isAuto && isAvailable { Text("A").font(.system(size: 13, weight: .bold)) }
            Text(dial.text(control)).font(.system(size: size, weight: .medium))
        }
        .foregroundStyle(isAuto || !isAvailable ? .white : .yellow)
        .opacity(isAvailable ? 1 : 0.4)
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, padding)
        .frame(minWidth: 52, minHeight: 32)
        .selection(isOwner, in: Capsule())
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
