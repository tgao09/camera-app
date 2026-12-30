import Accessibility
import CamCore
import SwiftUI

/// Everything at the bottom centre: the values, the dial above them, and one line above both.
/// 148 points high at most, which is the height of the place in `MainLayout`.
struct DialPanel: View {
    let dial: DialModel

    var body: some View {
        VStack(spacing: 4) {
            if let note = dial.note {
                Text(note.text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 28)
                    .glassPanel(radius: 14)
                    .frame(height: 44)
                    .transition(.opacity)
            } else if isOpen, dial.owner == .whiteBalance {
                WhiteBalanceStops(dial: dial)
            }
            if isOpen, let scale = dial.scale {
                TickDial(dial: dial, scale: scale)
            }
            if dial.showsAll || isOpen { ValuePill(dial: dial) } else { ValueSummary(dial: dial) }
        }
        .monospacedDigit()
        .animation(.easeOut(duration: 0.15), value: dial.owner)
        .animation(.easeOut(duration: 0.15), value: dial.note)
        .animation(.snappy(duration: 0.2), value: dial.showsAll)
        .onChange(of: dial.note) { _, note in
            if let note { AccessibilityNotification.Announcement(note.text).post() }
        }
    }

    private var isOpen: Bool { dial.owner != nil && !dial.isCoveredBySystem }
}

/// Four common lights, the lock, and the way to tint.
private struct WhiteBalanceStops: View {
    let dial: DialModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(padding: 10)
            row(padding: 5)
        }
    }

    private func row(padding: Double) -> some View {
        HStack(spacing: 2) {
            ForEach(DialModel.quickKelvins, id: \.self) { kelvin in
                stop(DialLabel.kelvin(kelvin), isOn: !dial.showsTint && dial.text(.whiteBalance) == DialLabel.kelvin(kelvin)
                    && !dial.isAuto(.whiteBalance), padding: padding) { dial.setQuickKelvin(kelvin) }
            }
            stop("Lock", isOn: dial.isWhiteBalanceLocked, padding: padding) { dial.toggleWhiteBalanceLock() }
                .opacity(dial.canLockWhiteBalance ? 1 : 0.35)
                .accessibilityHint("Holds the white balance that auto found")
            stop("Tint \(dial.tintText)", isOn: dial.showsTint, padding: padding) { dial.toggleTint() }
                .accessibilityHint("Puts tint on the dial")
        }
        .glassBacking(in: Capsule())
    }

    private func stop(_ title: String, isOn: Bool, padding: Double, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isOn ? .yellow : .white)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, padding)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
