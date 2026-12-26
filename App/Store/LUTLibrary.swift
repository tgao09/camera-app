import CamCore
import CryptoKit
import Foundation

/// One imported LUT.
struct LUTRecord: Codable, Hashable, Identifiable, Sendable {
    let sha256: String
    var name: String
    var input: CubeInput
    var addedAt: Date

    var id: String { "cube.\(sha256.prefix(12))" }
    var file: String { "\(sha256).cube" }
    var look: Look { Look(id: id, name: name, kind: .cube(file: file, input: input)) }
}

/// A good file that waits for the answer to "What does it expect?". It is already copied, but in no list yet.
struct LUTCandidate: Hashable, Identifiable, Sendable {
    let sha256: String
    let name: String
    let guess: CubeInput
    /// Set for a file from Documents/LUTs, so it isn't offered twice.
    var droppedKey: String?
    var id: String { sha256 }
}

enum LUTReadResult: Sendable {
    case new(LUTCandidate)
    case known(LUTRecord)
}

struct LUTImportError: LocalizedError, Equatable {
    let name: String
    let reason: String
    /// The file itself is bad. Otherwise something like a full phone was in the way, and it may work later.
    let isFinal: Bool
    var errorDescription: String? { "“\(name)” can't be imported. \(reason)" }
}

/// The imported LUTs: copies in Application Support, named by their SHA-256, and the list in `library.json`.
/// Every file is read and written here, away from the main thread.
actor LUTLibrary {
    struct Index: Codable, Sendable {
        var version = 1
        var luts: [LUTRecord] = []
        /// Files in Documents/LUTs that were imported, declined or refused.
        var handled: [String] = []
    }
    struct Dropped: Sendable {
        var candidates: [LUTCandidate] = []
        var errors: [LUTImportError] = []
    }

    private let folders: AppFolders
    private var index: Index
    private var waiting: Set<String> = []       // copies whose question isn't answered yet
    private var isTidy: Bool

    /// The list as it is on disk. Small, so the first screen can wait for it.
    nonisolated let recordsAtLaunch: [LUTRecord]
    /// The list was damaged. It was made again from the copies, without the names and inputs that were set by hand.
    nonisolated let wasReset: Bool

    init(folders: AppFolders) {
        self.folders = folders
        let (loaded, wasReset) = Self.load(folders)
        index = loaded
        recordsAtLaunch = loaded.luts
        self.wasReset = wasReset
        // Remove nothing on the word of a list that was damaged.
        isTidy = wasReset
    }

    var records: [LUTRecord] { index.luts }

    // MARK: Import

    /// Checks a file and copies it. Throws `LUTImportError`.
    func read(_ url: URL) throws -> LUTReadResult { try read(url, droppedKey: nil) }

    private func read(_ url: URL, droppedKey: String?) throws -> LUTReadResult {
        let name = url.deletingPathExtension().lastPathComponent
        do {
            let data = try Self.contents(of: url)
            let cube = try CubeFile(data: data)
            let sha256 = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            if let known = index.luts.first(where: { $0.sha256 == sha256 }) { return .known(known) }
            try data.write(to: copy(sha256), options: .atomic)
            waiting.insert(sha256)
            return .new(LUTCandidate(sha256: sha256, name: name, guess: .guess(from: cube.title, name),
                                     droppedKey: droppedKey))
        } catch {
            Log.warning(.looks, "LUT refused", ["error": "\(error)"])
            throw LUTImportError(name: name, reason: error.localizedDescription,
                                 isFinal: error is CubeFileError || (error as? CocoaError)?.code == .fileReadTooLarge)
        }
    }

    func add(_ candidate: LUTCandidate, input: CubeInput) throws -> LUTRecord {
        waiting.remove(candidate.sha256)
        if let known = index.luts.first(where: { $0.sha256 == candidate.sha256 }) { return known }
        let record = LUTRecord(sha256: candidate.sha256, name: candidate.name, input: input, addedAt: .now)
        try change {
            $0.luts.append(record)
            if let key = candidate.droppedKey { $0.handled.append(key) }
        }
        return record
    }

    /// The person doesn't want it. The file it came from stays where it is.
    func decline(_ candidate: LUTCandidate) throws {
        waiting.remove(candidate.sha256)
        if !index.luts.contains(where: { $0.sha256 == candidate.sha256 }) { try removeCopy(candidate.sha256) }
        if let key = candidate.droppedKey { try change { $0.handled.append(key) } }
    }

    /// Looks for new files in Documents/LUTs, folders inside it included. A file counts as new again when its size or
    /// date changes, so one that was still being copied gets a second chance.
    func scanDropped() throws -> Dropped {
        tidyUp()
        let folder = try folders.droppedLUTs()
        var found = Dropped(), keys: Set<String> = [], settled: [String] = []
        for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted()
        where path.lowercased().hasSuffix(".cube") && !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) {
            let url = folder.appending(path: path, directoryHint: .notDirectory)
            let facts = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
            guard let facts, facts.isRegularFile == true else { continue }
            let changed = facts.contentModificationDate?.timeIntervalSince1970 ?? 0
            let key = "\(path)|\(facts.fileSize ?? 0)|\(Int(changed))"
            keys.insert(key)
            guard !index.handled.contains(key) else { continue }
            do {
                switch try read(url, droppedKey: key) {
                case .known: settled.append(key)
                // The same file twice under two names is one question.
                case .new(let candidate) where found.candidates.contains(where: { $0.id == candidate.id }):
                    settled.append(key)
                case .new(let candidate): found.candidates.append(candidate)
                }
            } catch let error as LUTImportError {
                if error.isFinal { settled.append(key) }
                found.errors.append(error)
            }
        }
        let handled = index.handled.filter(keys.contains) + settled
        if handled != index.handled { try change { $0.handled = handled } }
        return found
    }

    // MARK: Changes

    func rename(_ id: String, to name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        try update(id) { $0.name = name }
    }

    func setInput(_ id: String, to input: CubeInput) throws { try update(id) { $0.input = input } }

    /// A copy in Documents/LUTs stays, and isn't offered again.
    func delete(_ id: String) throws {
        guard let record = index.luts.first(where: { $0.id == id }) else { return }
        try change { $0.luts.removeAll { $0.id == id } }
        try removeCopy(record.sha256)
    }

    private func update(_ id: String, _ change: (inout LUTRecord) -> Void) throws {
        guard let place = index.luts.firstIndex(where: { $0.id == id }) else { return }
        try self.change { change(&$0.luts[place]) }
    }

    // MARK: Disk

    /// Changes the list only if it could be saved too.
    private func change(_ change: (inout Index) -> Void) throws {
        var next = index
        change(&next)
        try Self.save(next, folders)
        index = next
    }

    private static func save(_ index: Index, _ folders: AppFolders) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(index).write(to: indexFile(folders), options: .atomic)
    }

    private func copy(_ sha256: String) throws -> URL {
        try folders.importedLUTs().appending(path: "\(sha256).cube", directoryHint: .notDirectory)
    }

    private func removeCopy(_ sha256: String) throws {
        let url = try copy(sha256)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    /// Once per launch: removes our copies of LUTs that were never added, because the app ended before the answer.
    private func tidyUp() {
        guard !isTidy else { return }
        isTidy = true
        let kept = Set(index.luts.map(\.sha256)).union(waiting)
        guard let folder = try? folders.importedLUTs(),
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name.hasSuffix(".cube") && !kept.contains(String(name.dropLast(".cube".count))) {
            try? FileManager.default.removeItem(at: folder.appending(path: name, directoryHint: .notDirectory))
        }
    }

    private static func indexFile(_ folders: AppFolders) throws -> URL {
        try folders.importedLUTs().appending(path: "library.json", directoryHint: .notDirectory)
    }

    private static func load(_ folders: AppFolders) -> (index: Index, wasReset: Bool) {
        do {
            let file = try indexFile(folders)
            guard FileManager.default.fileExists(atPath: file.path) else { return (Index(), false) }
            do {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                return (try decoder.decode(Index.self, from: Data(contentsOf: file)), false)
            } catch {
                Log.error(.looks, "LUT list unreadable", ["error": "\(error)"])
                let rebuilt = try rebuild(folders)
                // The damaged list stays in place until the new one is written, so a failure here changes nothing.
                do { try save(rebuilt, folders) } catch { Log.error(.looks, "LUT list not saved", ["error": "\(error)"]) }
                return (rebuilt, true)
            }
        } catch {
            Log.error(.looks, "LUT folder unusable", ["error": "\(error)"])
            return (Index(), true)
        }
    }

    /// A list of every copy in the folder, named by the title inside the file.
    private static func rebuild(_ folders: AppFolders) throws -> Index {
        let folder = try folders.importedLUTs()
        var index = Index()
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() where name.hasSuffix(".cube") {
            let sha256 = String(name.dropLast(".cube".count))
            let title = title(of: folder.appending(path: name, directoryHint: .notDirectory))
            index.luts.append(LUTRecord(sha256: sha256, name: title ?? "LUT \(sha256.prefix(6))",
                                        input: .guess(from: title), addedAt: .now))
        }
        return index
    }

    /// Only the start of the file, because this runs while the app opens.
    private static func title(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let start = try? handle.read(upToCount: 2048) else { return nil }
        for line in String(decoding: start, as: UTF8.self).split(whereSeparator: \.isNewline)
        where line.uppercased().hasPrefix("TITLE") {
            let title = line.dropFirst("TITLE".count).trimmingCharacters(in: CharacterSet(charactersIn: "\" \t"))
            return title.isEmpty ? nil : title
        }
        return nil
    }

    /// Files from the picker and from "Open in ProCam" need permission first, and may have to be downloaded.
    private static func contents(of url: URL) throws -> Data {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
        var outcome: Result<Data, any Error>?
        var problem: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { url in
            outcome = Result {
                // Before reading, because a video renamed to .cube could be larger than the memory.
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= CubeFile.maximumBytes else { throw CocoaError(.fileReadTooLarge) }
                return try Data(contentsOf: url)
            }
        }
        if let problem { throw problem }
        guard let outcome else { throw CocoaError(.fileReadUnknown) }
        return try outcome.get()
    }
}
