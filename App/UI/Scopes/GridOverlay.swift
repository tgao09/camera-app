import CamCore
import SwiftUI

/// Lines at the thirds of the picture, and a line in the middle that stays level while the phone turns.
struct GridOverlay: View {
    let level: LevelModel

    var body: some View {
        ZStack {
            Canvas { context, size in
                var lines = Path()
                for third in [1.0 / 3, 2.0 / 3] {
                    lines.move(to: CGPoint(x: size.width * third, y: 0))
                    lines.addLine(to: CGPoint(x: size.width * third, y: size.height))
                    lines.move(to: CGPoint(x: 0, y: size.height * third))
                    lines.addLine(to: CGPoint(x: size.width, y: size.height * third))
                }
                // The dark edge keeps them visible on a white wall.
                context.stroke(lines, with: .color(.black.opacity(0.25)), lineWidth: 2)
                context.stroke(lines, with: .color(.white.opacity(0.55)), lineWidth: 1)
            }
            LevelLine(level: level)
        }
        .task { await level.follow() }
    }
}

/// A view of its own, because it changes 30 times a second and the grid doesn't.
private struct LevelLine: View {
    let level: LevelModel

    var body: some View {
        if let now = level.level {
            let colour: Color = now.isLevel ? .green : .white
            ZStack {
                // Fixed ends to compare the line with.
                HStack(spacing: 148) {
                    bar(width: 14, colour: colour)
                    bar(width: 14, colour: colour)
                }
                bar(width: 136, colour: colour).rotationEffect(.degrees(now.degrees))
            }
            .accessibilityElement()
            .accessibilityLabel(now.isLevel ? "Level" : "Tilted by \(Int(abs(now.degrees).rounded())) degrees")
        }
    }

    private func bar(width: Double, colour: Color) -> some View {
        Capsule().fill(colour).frame(width: width, height: 2).shadow(color: .black.opacity(0.6), radius: 1)
    }
}
