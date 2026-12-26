import CamCore
import Foundation

/// The looks that tony saved, one file each in Application Support/Looks. Written away from the main thread.
actor SavedLooks {
    private let folders: AppFolders

    /// As they are on disk. A few small files, so the first screen can wait for them.
    nonisolated let looksAtLaunch: [Look]
    /// What to tell tony about looks that can't be read. Their files stay where they are.
    nonisolated let problem: String?

    init(folders: AppFolders) {
        self.folders = folders
        (looksAtLaunch, problem) = Self.load(folders)
    }

    /// Saves a new look under the first free ID, and returns it with that. A file counts as taken even if it can't be read.
    func create(_ look: Look) throws -> Look {
        let names = try FileManager.default.contentsOfDirectory(atPath: folders.savedLooks().path)
        var new = look
        // Folders on the phone don't care about capitals.
        new.id = SavedLookName.id(for: look.name, taken: names.filter { $0.hasSuffix(".json") }.map { $0.dropLast(5).lowercased() })
        try save(new)
        return new
    }

    /// Also replaces the look that has this ID.
    func save(_ look: Look) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(look).write(to: file(look.id), options: .atomic)
    }

    func delete(_ id: String) throws {
        do { try FileManager.default.removeItem(at: file(id)) } catch CocoaError.fileNoSuchFile {}
    }

    private func file(_ id: String) throws -> URL {
        try folders.savedLooks().appending(path: "\(id).json", directoryHint: .notDirectory)
    }

    private struct Unusable: Error { let reason: String }

    private static func load(_ folders: AppFolders) -> ([Look], String?) {
        let names: [String], folder: URL
        do {
            folder = try folders.savedLooks()
            names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") }
        } catch {
            Log.error(.looks, "saved looks unusable", ["error": "\(error)"])
            return ([], "Your saved looks can't be read.")
        }
        var looks: [Look] = [], unreadable = 0
        for name in names {
            do {
                let data = try Data(contentsOf: folder.appending(path: name, directoryHint: .notDirectory))
                let look = try JSONDecoder().decode(Look.self, from: data)
                if let reason = LookCatalog.problem(with: look) { throw Unusable(reason: reason) }
                guard name == "\(look.id).json", look.id.hasPrefix(SavedLookName.prefix) else {
                    throw Unusable(reason: "the file has another name than the look")
                }
                looks.append(look)
            } catch {
                unreadable += 1
                Log.error(.looks, "saved look unusable", ["file": name, "error": "\(error)"])
            }
        }
        return switch unreadable {
        case 0: (looks, nil)
        case 1: (looks, "A saved look can't be read.")
        default: (looks, "\(unreadable) saved looks can't be read.")
        }
    }
}
