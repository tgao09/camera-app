import CamCore
import CoreGraphics
import Foundation
import Observation

/// The color swatches of the Film Fridge, kept until the app ends. Reading a table takes a moment, so they come one after
/// the other.
@MainActor @Observable final class LookSwatches {
    /// The table that a look is shown by. A film look has the LUT that stands in for it. nil = there is none.
    private struct Table: Hashable, Sendable {
        var file: String
        var input: CubeInput
        var strength: Double

        init?(_ look: Look) {
            let shown = look.film == nil ? look : FilmEngine.bakedLUT(for: look)
            guard case .cube(let file, let input)? = shown?.kind else { return nil }
            self.file = file
            self.input = input
            strength = look.strength
        }
    }

    private var images: [Table: CGImage] = [:]
    @ObservationIgnored private let files: LUTFiles

    init(files: LUTFiles) { self.files = files }

    func image(of look: Look) -> CGImage? { Table(look).flatMap { images[$0] } }

    /// Makes the missing ones, in this order.
    func load(_ looks: [Look]) async {
        let files = files
        for table in looks.compactMap(Table.init) where images[table] == nil {
            let made = await Task.detached(priority: .userInitiated) { Self.make(table, files: files) }.value
            guard !Task.isCancelled else { return }
            images[table] = made
        }
    }

    private nonisolated static func make(_ table: Table, files: LUTFiles) -> CGImage? {
        do {
            let pixels = LookSwatch.pixels(try files.cube(table.file), input: table.input, strength: table.strength)
            guard let space = CGColorSpace(name: CGColorSpace.displayP3),
                  let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
            return CGImage(width: LookSwatch.columns, height: LookSwatch.rows, bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: LookSwatch.columns * 4, space: space,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data,
                           decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        } catch {
            Log.error(.looks, "no swatch", ["file": table.file, "error": "\(error)"])
            return nil
        }
    }
}
