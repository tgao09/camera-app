import CamCore
import SwiftUI

/// The Film Fridge: every look there is. The ones in the bar come first and can be dragged into another order, the others
/// wait below until they are added. A tap on a look uses it at once, without adding it.
struct LookFridge: View {
    static let title = "Film Fridge"
    static let icon = "refrigerator"

    let looks: LooksModel
    /// The look in use where the fridge was opened: in the camera, or on a photo or take.
    let current: Look?
    let use: (Look) -> Void
    @State private var swatches: [String: Image] = [:]

    var body: some View {
        List {
            Section {
                ForEach(looks.bar) { look in row(look, isInBar: true) }
                    .onMove { looks.moveInBar(from: $0, to: $1) }
                if looks.bar.isEmpty {
                    Text("Nothing yet. Tap + on a look to add it.").foregroundStyle(.secondary)
                }
            } header: {
                Text("In your bar")
            } footer: {
                if looks.bar.count > 1 { Text("Hold and drag to change the order.") }
            }
            ForEach(LookGroup.list(looks.rest)) { group in
                Section(group.family.title) { ForEach(group.looks) { look in row(look, isInBar: false) } }
            }
        }
        .animation(.snappy(duration: 0.25), value: looks.bar.map(\.id))
        .task(id: looks.looks.map(\.id)) { await loadSwatches() }
    }

    private func row(_ look: Look, isInBar: Bool) -> some View {
        HStack(spacing: 12) {
            Button { use(look) } label: {
                HStack(spacing: 12) {
                    swatch(look)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(look.name).font(.system(size: 16, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                            if look.id == current?.id {
                                Image(systemName: "checkmark").font(.system(size: 13, weight: .bold)).foregroundStyle(.yellow)
                            }
                        }
                        Text(note(on: look)).font(.system(size: 13)).foregroundStyle(Color.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(look.name). \(note(on: look))")
            .accessibilityHint("Uses this look")
            .accessibilityAddTraits(look.id == current?.id ? [.isButton, .isSelected] : .isButton)
            Button {
                if isInBar { looks.removeFromBar(look) } else { looks.addToBar(look) }
            } label: {
                Image(systemName: isInBar ? "minus.circle" : "plus.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(isInBar ? Color.secondary : Color.yellow)
                    .frame(width: MainLayout.touch, height: MainLayout.touch)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(isInBar ? "Take \(look.name) out of the bar" : "Add \(look.name) to the bar")
        }
        // Or a tap on the row would press both buttons.
        .buttonStyle(.borderless)
    }

    private func note(on look: Look) -> String {
        if let record = looks.record(of: look) { return "LUT for \(record.input.title)" }
        return looks.isSaved(look) ? "Saved by you" : look.note
    }

    // MARK: Swatches

    private func swatch(_ look: Look) -> some View {
        ZStack {
            Color.white.opacity(0.1)
            // Smooth from bright to dark is more useful than sixteen steps, and the colors next to each other may blend.
            swatches[look.id]?.resizable().interpolation(.medium)
        }
        .frame(width: 72, height: 44)
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityHidden(true)
    }

    /// Reading a LUT takes a moment, so they appear one after the other.
    private func loadSwatches() async {
        let files = looks.files
        for look in looks.looks where swatches[look.id] == nil {
            let made = await Task.detached(priority: .userInitiated) { Self.swatch(of: look, files: files) }.value
            guard !Task.isCancelled else { return }
            if let made { swatches[look.id] = Image(decorative: made, scale: 1) }
        }
    }

    /// Film looks are shown by the LUT that stands in for them. nil when there is no table to read.
    private nonisolated static func swatch(of look: Look, files: LUTFiles) -> CGImage? {
        guard case .cube(let file, let input)? = (look.film == nil ? look : FilmEngine.bakedLUT(for: look))?.kind else { return nil }
        do {
            let pixels = LookSwatch.pixels(try files.cube(file), input: input, strength: look.strength)
            guard let space = CGColorSpace(name: CGColorSpace.displayP3),
                  let data = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
            return CGImage(width: LookSwatch.columns, height: LookSwatch.rows, bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: LookSwatch.columns * 4, space: space,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data,
                           decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        } catch {
            Log.error(.looks, "no swatch", ["look": look.id, "error": "\(error)"])
            return nil
        }
    }
}

/// The fridge as the camera opens it, with the way to import more.
struct CameraFridge: View {
    let model: AppModel

    var body: some View {
        LookFridge(looks: model.looks, current: model.looks.active) { look in
            model.looks.apply(look)
            model.screen.sheet = nil
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Import LUT", systemImage: "square.and.arrow.down") {
                    model.screen.sheet = nil
                    Task {
                        // iOS drops a file picker that comes while the sheet still closes.
                        try? await Task.sleep(for: .milliseconds(700))
                        model.looks.isPickingFiles = true
                    }
                }
            }
        }
    }
}

extension Look {
    /// One line on a look of the app. No film brands: those stand only in the credits.
    fileprivate var note: String {
        guard let film else { return "Your normal colors, for grain and glow alone" }
        return switch film.stockID {
        case "vision250d": "Movie film for daylight"
        case "vision500t": "Movie film for lamps at night, best at 3200 K"
        case "portra400": "Soft color for people"
        case "gold200": "Warm snapshot color"
        case "cinestill800t": "Night lights with a strong red glow"
        case "velvia50": "Vivid color, high contrast"
        case "kodachrome64": "Slide film from the old days"
        case "trix400": "Black and white"
        default: "Film look"
        }
    }
}
