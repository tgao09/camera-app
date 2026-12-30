/// Which looks the bars show, in the order the person put them. All others are in the Film Fridge.
public struct LookBar: Codable, Hashable, Sendable {
    /// IDs of looks. One can be missing right now, for example while the film engine starts, and keeps its place.
    public private(set) var ids: [String] = []

    public init(_ ids: [String] = []) { ids.forEach { add($0) } }

    // In the settings file it is just the list.
    public init(from decoder: any Decoder) throws { self.init(try [String](from: decoder)) }
    public func encode(to encoder: any Encoder) throws { try ids.encode(to: encoder) }

    public func contains(_ id: String) -> Bool { ids.contains(id) }

    /// At the end, or right behind `other` if that one is in the bar.
    public mutating func add(_ id: String, after other: String? = nil) {
        guard !contains(id) else { return }
        ids.insert(id, at: ids.firstIndex { $0 == other }.map { $0 + 1 } ?? ids.count)
    }

    public mutating func remove(_ id: String) { ids.removeAll { $0 == id } }

    /// `shown` are the looks of the bar as the list has them. `offsets` go in front of the one at `target`, as SwiftUI's
    /// `onMove` counts it. The ones that aren't shown end up behind.
    public mutating func move(_ shown: [String], from offsets: some Collection<Int>, to target: Int) {
        let picked = offsets.sorted().filter(shown.indices.contains)
        func rest(_ part: Range<Int>) -> [String] { part.filter { !picked.contains($0) }.map { shown[$0] } }
        let place = min(max(target, 0), shown.count)
        let moved = rest(0..<place) + picked.map { shown[$0] } + rest(place..<shown.count)
        ids = moved.filter(contains) + ids.filter { !moved.contains($0) }
    }

    /// The looks of the bar out of `all`.
    public func looks(from all: [Look]) -> [Look] {
        ids.compactMap { id in all.first { $0.id == id } }
    }
}
