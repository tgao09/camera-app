import CamCore
import SwiftUI

/// What the false colors mean, from bright to dark. Anything else on the picture is its own grey.
struct FalseColourLegend: View {
    let isPhoto: Bool

    private struct Band: Identifiable {
        let name: String
        let stops: String
        let colour: SIMD4<Float>
        var id: String { name }
    }

    private var bands: [Band] {
        var bands = [Band(name: "Clipped", stops: "", colour: PreviewPalette.clipped)]
        // The preview of a photo has no Log clip point to be near to, so the renderer never draws this one there.
        if !isPhoto { bands.append(Band(name: "Near clip", stops: "", colour: PreviewPalette.nearlyClipped)) }
        return bands + [
            Band(name: "Light skin", stops: "+1", colour: PreviewPalette.lightSkin),
            Band(name: "Grey", stops: "0", colour: PreviewPalette.middleGrey),
            Band(name: "Shadow", stops: "< −4", colour: PreviewPalette.deepShadow),
            Band(name: "Noise", stops: "< −6", colour: PreviewPalette.noise),
        ]
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(bands) { band in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(colour(band.colour)).frame(width: 10, height: 12)
                    Text(band.name)
                    Spacer(minLength: 2)
                    Text(band.stops).monospacedDigit()
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(height: 17)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(.black.opacity(0.6), in: .rect(cornerRadius: 10))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Legend of the false colors, in stops from middle grey")
    }

    private func colour(_ value: SIMD4<Float>) -> Color {
        Color(.displayP3, red: Double(value.x), green: Double(value.y), blue: Double(value.z))
    }
}
