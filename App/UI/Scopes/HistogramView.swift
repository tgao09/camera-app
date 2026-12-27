import CamCore
import SwiftUI

/// Red, green and blue over stops from middle grey, with marks at middle grey and at the clip point.
struct HistogramView: View {
    /// nil: switched on, but no frame was counted yet.
    let reading: HistogramReading?
    let clipStops: Double?
    /// Whether a photo of this mode also has a RAW file.
    var hasRAW = true

    var body: some View {
        VStack(spacing: 2) {
            chart
            axis.frame(height: 16)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.black.opacity(0.6), in: .rect(cornerRadius: 10))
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
            Self.mark(0, colour: .white.opacity(0.8), in: context, size: size)
            if let clipStops { Self.mark(clipStops, colour: .red, in: context, size: size) }
            if clipStops == nil, let white { Self.mark(white, colour: .orange, in: context, size: size) }
        }
        .overlay(alignment: .topLeading) {
            if let source {
                Text(source).font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.85))
            }
        }
    }

    /// Photo mode's preview ends at white. The RAW file keeps more above it, so this isn't called the clip point.
    private var white: Double? { reading?.kind == .photoPreview ? log2(1 / 0.18) : nil }

    /// Says when the numbers aren't those of the file.
    private var source: String? {
        switch reading?.kind {
        case .photoPreview: hasRAW ? "preview, RAW keeps more" : "preview"
        case .rawPreviewYCbCr: "estimated"
        case .log2YCbCr, .bayer12, nil: nil
        }
    }

    private var axis: some View {
        GeometryReader { geometry in
            label("−8", at: -8, width: geometry.size.width)
            label("0", at: 0, width: geometry.size.width)
            if let clipStops { label("clip", at: clipStops, width: geometry.size.width, colour: .red) }
            if clipStops == nil, let white { label("clips", at: white, width: geometry.size.width, colour: .orange) }
            // From about 4.5 stops up, the two would touch.
            if (clipStops ?? 0) < 4 { label("+7", at: 7, width: geometry.size.width) }
        }
    }

    private func label(_ text: String, at stops: Double, width: Double, colour: Color = .white) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(colour)
            .fixedSize()
            // Centred on its mark, but never past the ends.
            .position(x: min(max(StopAxis.position(ofStops: stops) * width, 9), width - 9), y: 8)
    }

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
