import Foundation

/// What belongs together in one day's folder: a movie, its details, and its finished copies.
public struct TakeFiles: Hashable, Sendable {
    public var name: TakeName?          // nil = a movie that ProCam didn't name
    public var movie: String            // the clean take, or its first finished copy when the clean take is gone
    public var sidecar: String?
    public var copies: [String]         // finished copies, without `movie`
    public var isCleanTake: Bool

    /// Sorts a folder into takes, the newest first. Hidden files, such as a copy that isn't finished yet, are left out.
    public static func sorted(_ fileNames: some Sequence<String>) -> [TakeFiles] {
        var groups: [TakeName: (clean: [String], copies: [String], sidecars: [String])] = [:]
        var foreign: [String] = []
        for file in fileNames where !file.hasPrefix(".") {
            let ending = (file as NSString).pathExtension.lowercased()
            guard ending == "mov" || ending == "json" else { continue }
            guard let name = TakeName(fileName: file), name.series == .video else {
                if ending == "mov" { foreign.append(file) }
                continue
            }
            if ending == "json" {
                groups[name, default: ([], [], [])].sidecars.append(file)
            } else if file.dropFirst(name.stem.count).hasPrefix("_LOOK-") {
                groups[name, default: ([], [], [])].copies.append(file)
            } else {
                groups[name, default: ([], [], [])].clean.append(file)
            }
        }
        var takes: [TakeFiles] = []
        for (name, group) in groups.sorted(by: { ($0.key.number, $0.key.stem) > ($1.key.number, $1.key.stem) }) {
            let copies = group.copies.sorted()
            let sidecar = group.sidecars.contains(name.sidecar) ? name.sidecar : group.sidecars.min()
            // More than one only if somebody copied the file in the Files app. The original has the shortest name.
            let clean = group.clean.sorted { ($0.count, $0) < ($1.count, $1) }
            if let first = clean.first {
                takes.append(TakeFiles(name: name, movie: first, sidecar: sidecar, copies: copies, isCleanTake: true))
                for other in clean.dropFirst() {
                    takes.append(TakeFiles(name: name, movie: other, sidecar: nil, copies: [], isCleanTake: true))
                }
            } else if let first = copies.first {
                takes.append(TakeFiles(name: name, movie: first, sidecar: sidecar, copies: Array(copies.dropFirst()),
                                       isCleanTake: false))
            }
        }
        return takes + foreign.sorted(by: >).map {
            TakeFiles(name: nil, movie: $0, sidecar: nil, copies: [], isCleanTake: true)
        }
    }
}

/// The words tony may add to a movie's name: `A003_1530_24mm_LOG2 beach.mov`. The part before the first space stays,
/// because the number, the details and the finished copies are found by it.
public enum TakeTitle {
    public static func title(of movie: String) -> String {
        let base = (movie as NSString).deletingPathExtension
        guard TakeName(fileName: movie) != nil else { return base }
        return String(base.drop { $0 != " " }.dropFirst())
    }

    /// The same name if nothing usable is left of `title`, for a movie that ProCam didn't name.
    public static func renaming(_ movie: String, to title: String) -> String {
        let ending = (movie as NSString).pathExtension
        let clean = cleaned(title)
        guard TakeName(fileName: movie) != nil else { return clean.isEmpty ? movie : "\(clean).\(ending)" }
        let fixed = (movie as NSString).deletingPathExtension.prefix { $0 != " " }
        return clean.isEmpty ? "\(fixed).\(ending)" : "\(fixed) \(clean).\(ending)"
    }

    /// Leaves only what iOS and Windows both allow in a file name.
    static func cleaned(_ title: String) -> String {
        let forbidden = Set("/\\:*?\"<>|")
        var text = String(title.map { character in
            forbidden.contains(character) || character.unicodeScalars.contains { $0.properties.generalCategory == .control }
                ? "-" : character
        })
        // iOS allows 255 bytes for the whole name, and one emoji can take 25.
        while text.count > 60 || text.utf8.count > 160 { text.removeLast() }
        let ends = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))
        return text.trimmingCharacters(in: ends)
    }
}
