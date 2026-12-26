import CamCore
import SwiftUI

/// Clip points over ISO: a dot for every measured point, a line for the curve that the zebras use.
struct CalibrationChart: View {
    let record: CalibrationRecord

    private nonisolated static let isoRange = 50.0...6400.0
    private nonisolated static let top = 6.5        // stops, a little above the end of Apple Log
    private nonisolated static let left = 22.0, bottom = 18.0

    private struct Series: Sendable {
        let curve: ClipCurve
        let points: [ClipSample]
        let colour: Color
    }

    private var series: [Series] {
        func points(_ code: (ClipPoint) -> Double?) -> [ClipSample] {
            record.points.compactMap { point in code(point).map { ClipSample(iso: point.iso, code: $0) } }
        }
        return [
            Series(curve: record.calibration.red, points: points { $0.red }, colour: Color(red: 1, green: 0.35, blue: 0.3)),
            Series(curve: record.calibration.green, points: points { $0.green }, colour: Color(red: 0.3, green: 0.85, blue: 0.35)),
            Series(curve: record.calibration.blue, points: points { $0.blue }, colour: Color(red: 0.4, green: 0.6, blue: 1)),
        ]
    }

    /// The lowest whole stop that keeps everything in the picture.
    private func floorStops(_ series: [Series]) -> Double {
        let codes = series.flatMap { [$0.curve.code(iso: Self.isoRange.lowerBound)] + $0.points.map(\.code) }
        return max(0, (StopAxis.stops(ofCode: codes.min() ?? 0.75) - 0.2).rounded(.down))
    }

    var body: some View {
        let series = self.series
        let lowest = floorStops(series)
        Canvas { context, size in
            let plot = CGRect(x: Self.left, y: 4, width: size.width - Self.left - 6, height: size.height - Self.bottom - 4)
            func place(iso: Double, code: Double) -> CGPoint {
                let along = log2(iso / Self.isoRange.lowerBound) / log2(Self.isoRange.upperBound / Self.isoRange.lowerBound)
                let up = (StopAxis.stops(ofCode: code) - lowest) / (Self.top - lowest)
                return CGPoint(x: plot.minX + along * plot.width, y: plot.maxY - min(max(up, 0), 1) * plot.height)
            }
            func label(_ text: String) -> Text {
                Text(text).font(.system(size: 11)).monospacedDigit().foregroundStyle(.white.opacity(0.7))
            }
            for stops in stride(from: lowest, through: 6, by: 1) {
                let y = plot.maxY - (stops - lowest) / (Self.top - lowest) * plot.height
                context.fill(Path(CGRect(x: plot.minX, y: y, width: plot.width, height: 0.5)), with: .color(.white.opacity(0.2)))
                context.draw(label("+\(Int(stops))"), at: CGPoint(x: plot.minX - 4, y: y), anchor: .trailing)
            }
            for iso in [100.0, 400, 1600, 6400] {
                let x = place(iso: iso, code: 1).x
                context.draw(label("\(Int(iso))"), at: CGPoint(x: x, y: plot.maxY + 4), anchor: iso == 6400 ? .topTrailing : .top)
            }
            for one in series {
                var line = Path()
                for step in 0...70 {
                    let iso = Self.isoRange.lowerBound * exp2(Double(step) / 10)
                    let point = place(iso: iso, code: one.curve.code(iso: iso))
                    if step == 0 { line.move(to: point) } else { line.addLine(to: point) }
                }
                context.stroke(line, with: .color(one.colour), lineWidth: 1.5)
                for point in one.points {
                    let centre = place(iso: point.iso, code: point.code)
                    context.fill(Path(ellipseIn: CGRect(x: centre.x - 2.5, y: centre.y - 2.5, width: 5, height: 5)),
                                 with: .color(one.colour))
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Clip point in stops above middle grey, over ISO")
    }
}
