import CamCore
import SwiftUI

/// Red, green and blue over stops from middle grey. Small and without words, because it stands beside the picture:
/// the white line is middle grey, the red one the clip point. Orange instead of red is where the preview of a photo
/// ends. Its RAW file keeps more.
struct HistogramView: View {
    /// nil: switched on, but no frame was counted yet.
    let reading: HistogramReading?
    let clipStops: Double?
    /// Without a black bar beside the picture it needs something dark behind it.
    let isOverPicture: Bool

    var body: some View {
        chart
            .padding(isOverPicture ? 6 : 0)
            .background(.black.opacity(isOverPicture ? 0.35 : 0), in: .rect(cornerRadius: 12))
            .accessibilityElement()
            .accessibilityLabel("Histogram")
    }

    private var chart: some View {
        Canvas { context, size in
            if let reading {
                let channels = [reading.histogram.red, reading.histogram.green, reading.histogram.blue]
                    .map(StopAxis.columns)
                let full = StopAxis.fullHeight(channels)
                let colours = [Color(red: 1, green: 0.1, blue: 0.1), Color(red: 0.1, green: 0.85, blue: 0.1),
                               Color(red: 0.2, green: 0.35, blue: 1)]
                // Added up like light, so equal channels come out nearly white.
                context.drawLayer { layer in
                    layer.blendMode = .plusLighter
                    for (columns, colour) in zip(channels, colours) {
                        layer.fill(Self.shape(columns, full: full, size: size), with: .color(colour.opacity(0.85)))
                    }
                }
            }
            context.fill(Path(CGRect(x: 0, y: size.height - 1, width: size.width, height: 1)), with: .color(.white.opacity(0.3)))
            Self.mark(0, colour: .white.opacity(0.6), in: context, size: size)
            if let clipStops {
                Self.mark(clipStops, colour: .red, in: context, size: size)
            } else if let white {
                Self.mark(white, colour: .orange, in: context, size: size)
            }
        }
    }

    /// Photo mode's preview ends at white. The RAW file keeps more above it, so this isn't called the clip point.
    private var white: Double? { reading?.kind == .photoPreview ? log2(1 / 0.18) : nil }

    private nonisolated static func shape(_ columns: [Double], full: Double, size: CGSize) -> Path {
        var path = Path()
        let step = size.width / Double(columns.count)
        path.move(to: CGPoint(x: 0, y: size.height))
        for (index, count) in columns.enumerated() {
            let y = size.height * (1 - min(count / full, 1))
            path.addLine(to: CGPoint(x: Double(index) * step, y: y))
            path.addLine(to: CGPoint(x: Double(index + 1) * step, y: y))
        }
        path.addLine(to: CGPoint(x: size.width, y: size.height))
        path.closeSubpath()
        return path
    }

    private nonisolated static func mark(_ stops: Double, colour: Color, in context: GraphicsContext, size: CGSize) {
        let x = StopAxis.position(ofStops: stops) * size.width
        context.fill(Path(CGRect(x: min(x, size.width - 1) - 0.5, y: 0, width: 1.5, height: size.height)), with: .color(colour))
    }
}
