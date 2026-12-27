import Foundation

/// The sliders of the look editor. The raw values are written to the settings, so they never change.
public enum LookSlider: String, Codable, CaseIterable, Sendable {
    case exposure, printLight, pushPull, strength, grain, halation, mist, vignette, gateWeave, anamorphic, flareTint, flareHue

    /// The blue of most anamorphic coatings.
    public static let usualFlareHue = 0.62

    /// For the screen.
    public var title: String {
        switch self {
        case .exposure: "Exposure"
        case .printLight: "Print light"
        case .pushPull: "Push or pull"
        case .strength: "Strength"
        case .grain: "Grain"
        case .halation: "Halation"
        case .mist: "Mist"
        case .vignette: "Vignette"
        case .gateWeave: "Gate weave"
        case .anamorphic: "Anamorphic"
        case .flareTint: "Flare tint"
        case .flareHue: "Flare color"
        }
    }

    /// The same ranges as in `LookCatalog.problem(with:)`.
    public var range: ClosedRange<Double> {
        switch self {
        case .exposure, .printLight, .pushPull: -2...2
        case .grain, .halation: 0...2
        case .strength, .mist, .vignette, .gateWeave, .anamorphic, .flareTint, .flareHue: 0...1
        }
    }

    /// These are only made for video.
    public var worksForPhotos: Bool { self != .gateWeave && self != .anamorphic && !isForFlares }

    /// Does nothing while the anamorphic slider is at 0.
    public var isForFlares: Bool { self == .flareTint || self == .flareHue }

    public var isInStops: Bool { range.lowerBound < 0 }

    /// The nearest value that the slider can stand on: tenths of a stop, or hundredths.
    public func rounded(_ value: Double) -> Double {
        guard value.isFinite else { return range.lowerBound <= 0 ? 0 : range.lowerBound }
        let steps = isInStops ? 10.0 : 100
        // Adding 0 turns -0 into 0.
        return (min(max(value, range.lowerBound), range.upperBound) * steps).rounded() / steps + 0
    }

    /// "+0.5" for stops, "50" for half of the full effect, "Blue" for a color.
    public func text(_ value: Double) -> String {
        if self == .flareHue {
            let names = ["Red", "Orange", "Yellow", "Lime", "Green", "Mint", "Cyan", "Blue", "Blue", "Purple", "Magenta", "Pink"]
            return names[Int((min(max(value, 0), 1) * 12).rounded()) % 12]
        }
        guard isInStops else { return String(format: "%.0f", value * 100) }
        return value == 0 ? "0" : String(format: "%+.1f", value)
    }
}

extension Look {
    /// What this look can be changed by, in the order of the screen. A LUT has no print and can't be pushed, but it can
    /// be mixed with the normal view.
    public var sliders: [LookSlider] {
        switch kind {
        case .film: [.exposure, .printLight, .pushPull, .grain, .halation, .mist, .anamorphic, .flareTint, .flareHue, .vignette, .gateWeave]
        case .cube: [.strength, .exposure, .grain, .halation, .mist, .anamorphic, .flareTint, .flareHue, .vignette]
        }
    }

    /// Without those that would do nothing now: a flare needs the lens, and its color some tint.
    public var usefulSliders: [LookSlider] {
        let hasFlares = (self[.anamorphic] ?? 0) > 0, isTinted = (self[.flareTint] ?? 0) > 0
        return sliders.filter { !$0.isForFlares || hasFlares && ($0 == .flareTint || isTinted) }
    }

    /// nil for a slider that this look doesn't have. Setting one of those changes nothing.
    public subscript(slider: LookSlider) -> Double? {
        get {
            switch kind {
            case .film(let film):
                return Self.path(slider).map { film[keyPath: $0] }
            case .cube:
                if slider == .strength { return strength }
                return Self.effectPath(slider).map { (effects ?? LookEffects())[keyPath: $0] }
            }
        }
        set {
            guard let newValue else { return }
            switch kind {
            case .film(var film):
                guard let path = Self.path(slider) else { return }
                film[keyPath: path] = newValue
                kind = .film(film)
            case .cube:
                if slider == .strength {
                    strength = newValue
                } else if let path = Self.effectPath(slider) {
                    var changed = effects ?? LookEffects()
                    changed[keyPath: path] = newValue
                    // The plain LUT again, which costs nothing extra to draw.
                    effects = changed == LookEffects() ? nil : changed
                }
            }
        }
    }

    /// The look with its sliders moved. `values` is keyed by `LookSlider.rawValue`. What this look doesn't have is left out.
    public func moved(to values: [String: Double]) -> Look {
        var look = self
        for slider in sliders {
            if let value = values[slider.rawValue] { look[slider] = slider.rounded(value) }
        }
        return look
    }

    private static func path(_ slider: LookSlider) -> WritableKeyPath<FilmSettings, Double>? {
        switch slider {
        case .exposure: \.exposureEV
        case .printLight: \.printEV
        case .pushPull: \.pushPullStops
        case .strength: nil
        case .grain: \.grain
        case .halation: \.halation
        case .mist: \.mist
        case .vignette: \.vignette
        case .gateWeave: \.gateWeave
        case .anamorphic: \.anamorphic
        case .flareTint: \.flareTint
        case .flareHue: \.flareHue
        }
    }

    private static func effectPath(_ slider: LookSlider) -> WritableKeyPath<LookEffects, Double>? {
        switch slider {
        case .exposure: \.exposureEV
        case .printLight, .pushPull, .strength, .gateWeave: nil
        case .grain: \.grain
        case .halation: \.halation
        case .mist: \.mist
        case .vignette: \.vignette
        case .anamorphic: \.anamorphic
        case .flareTint: \.flareTint
        case .flareHue: \.flareHue
        }
    }
}

extension Look {
    /// Without what only video gets, so that the preview doesn't promise it.
    public var forPhotos: Look {
        var look = self
        for slider in sliders where !slider.worksForPhotos { look[slider] = slider == .flareHue ? LookSlider.usualFlareHue : 0 }
        return look
    }

    /// What kind of thing this is, in the words of the screen.
    public enum Family: String, Sendable {
        case effects        // no film and no LUT, only grain, glow and the like
        case film           // the app's own simulation of film layers, grain and print
        case lut            // a color table

        public var title: String {
            switch self {
            case .effects: "No film"
            case .film: "Film simulation"
            case .lut: "LUT"
            }
        }
    }

    /// Comes with the app: Apple's normal picture, with the sliders for grain, halation and mist.
    public static let effectsOnlyID = "cube.neutral709"

    public var family: Family {
        if id == Self.effectsOnlyID { return .effects }
        // A film look whose LUT stands in for the engine keeps its ID, and is still a film to the person.
        return id.hasPrefix("film.") ? .film : { if case .film = kind { .film } else { .lut } }()
    }

    /// What a Log 2 export adds to the picture. It has no look, because the file stays Log.
    public static func log(_ effects: LookEffects) -> Look {
        var names: [String] = []
        if effects.halation > 0 { names.append("halation") }
        if effects.mist > 0 { names.append("mist") }
        if effects.anamorphic > 0 { names.append("anamorphic") }
        return Look(id: (["log2"] + names).joined(separator: "-"), name: (["Log 2"] + names).joined(separator: " + "),
                    kind: .cube(file: "bundle:neutral709.cube", input: .appleLog2), effects: effects)
    }
}

/// The names and IDs of looks that a person saves.
public enum SavedLookName {
    public static let prefix = "mine."

    /// "mine.warm-evening". The ID becomes a part of file names on Windows too, so only plain letters and digits go in.
    /// It stays the same when the look gets another name.
    public static func id(for name: String, taken: some Sequence<String>) -> String {
        let words = name.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        let slug = String(words.joined(separator: "-").prefix(40))
        return free(prefix + (slug.isEmpty ? "look" : slug), separator: "-", taken: Set(taken))
    }

    /// "Day 250 copy", or "Day 250 copy 2" when that is taken.
    public static func suggestion(for name: String, taken: some Sequence<String>) -> String {
        free(name.hasSuffix(" copy") ? name : name + " copy", separator: " ", taken: Set(taken))
    }

    private static func free(_ name: String, separator: String, taken: Set<String>) -> String {
        var result = name, number = 2
        while taken.contains(result) {
            result = "\(name)\(separator)\(number)"
            number += 1
        }
        return result
    }
}
