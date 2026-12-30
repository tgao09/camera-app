import Foundation

/// The looks in `looks.json`, in the order of the file. A bad entry is left out and doesn't cost the others.
public struct LookCatalog: Sendable {
    public struct Dropped: Hashable, Sendable {
        public var position: Int        // counted from 1
        public var id: String?
        public var reason: String
    }

    public private(set) var looks: [Look] = []
    public private(set) var dropped: [Dropped] = []

    /// Throws only when the file as a whole isn't a JSON list.
    public init(data: Data) throws {
        var seen: Set<String> = []
        for (index, attempt) in try JSONDecoder().decode([Attempt].self, from: data).enumerated() {
            let reason: String
            switch attempt.result {
            case .failure(let error):
                reason = Self.explain(error)
            case .success(let look):
                if let problem = Self.problem(with: look) {
                    reason = problem
                } else if !seen.insert(look.id).inserted {
                    reason = "another look before it has the same id"
                } else {
                    looks.append(look)
                    continue
                }
            }
            dropped.append(Dropped(position: index + 1, id: attempt.id, reason: reason))
        }
    }

    /// Why a look can't be used, or nil. The ranges are those of the sliders.
    public static func problem(with look: Look) -> String? {
        if look.id.isEmpty { return "id is empty" }
        if look.name.isEmpty { return "name is empty" }
        guard (0...1).contains(look.strength) else { return "strength is outside 0 to 1" }
        switch look.kind {
        case .cube(let file, _):
            let name = file.hasPrefix("bundle:") ? String(file.dropFirst("bundle:".count)) : file
            if name.isEmpty { return "file is empty" }
            // The path is joined to the LUT folder and must stay inside it.
            if name.hasPrefix("/") || name.split(separator: "/").contains("..") { return "file isn't a plain path" }
            guard let effects = look.effects else { return nil }
            return firstOutside([
                ("exposureEV", effects.exposureEV, -2...2), ("grain", effects.grain, 0...2),
                ("halation", effects.halation, 0...2), ("mist", effects.mist, 0...1),
                ("vignette", effects.vignette, 0...1), ("anamorphic", effects.anamorphic, 0...1),
                ("flareTint", effects.flareTint, 0...1), ("flareHue", effects.flareHue, 0...1),
            ])
        case .film(let film):
            if film.stockID.isEmpty { return "stockID is empty" }
            if film.printID?.isEmpty == true { return "printID is empty" }
            let sliders: [(String, Double, ClosedRange<Double>)] = [
                ("exposureEV", film.exposureEV, -2...2), ("printEV", film.printEV, -2...2),
                ("pushPullStops", film.pushPullStops, -2...2), ("grain", film.grain, 0...2),
                ("halation", film.halation, 0...2), ("mist", film.mist, 0...1), ("vignette", film.vignette, 0...1),
                ("gateWeave", film.gateWeave, 0...1), ("anamorphic", film.anamorphic, 0...1),
                ("flareTint", film.flareTint, 0...1), ("flareHue", film.flareHue, 0...1),
            ]
            if let problem = firstOutside(sliders) { return problem }
            if !(film.gateWidthMM > 0) { return "gateWidthMM must be above 0" }
            guard let tone = film.tone else { return nil }
            return firstOutside([
                ("saturation", tone.saturation, 0...1), ("shadows", tone.shadows, 0...1),
                ("softness", tone.softness, 0...4), ("grainColour", tone.grainColour, 0...1),
            ])
        }
        return nil
    }

    private static func firstOutside(_ sliders: [(String, Double, ClosedRange<Double>)]) -> String? {
        for (name, value, range) in sliders where !range.contains(value) {
            return "\(name) is outside \(Int(range.lowerBound)) to \(Int(range.upperBound))"
        }
        return nil
    }

    private struct Attempt: Decodable {
        private struct Named: Decodable { var id: String }
        var id: String?
        var result: Result<Look, any Error>
        init(from decoder: any Decoder) {
            id = try? Named(from: decoder).id
            result = Result { try Look(from: decoder) }
        }
    }

    private static func explain(_ error: any Error) -> String {
        func place(_ path: [any CodingKey]) -> String {
            let keys = path.filter { $0.intValue == nil }.map(\.stringValue)
            return keys.isEmpty ? "the entry" : keys.joined(separator: ".")
        }
        return switch error {
        case DecodingError.keyNotFound(let key, let context): "\(place(context.codingPath + [key])) is missing"
        case DecodingError.valueNotFound(_, let context): "\(place(context.codingPath)) is empty"
        case DecodingError.typeMismatch(_, let context): "\(place(context.codingPath)) has the wrong type"
        case DecodingError.dataCorrupted(let context): "\(place(context.codingPath)) isn't valid"
        default: "\(error)"
        }
    }
}
