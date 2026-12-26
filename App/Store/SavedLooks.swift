import CamCore
import Foundation

/// The looks that tony saved, one file each in Application Support/Looks. Written away from the main thread.
actor SavedLooks {
    private let folders: AppFolders

    /// As they are on disk. A few small files, so the first screen can wait for them.
    nonisolated let looksAtLaunch: [Look]
    /// Files that can't be read. They stay where they are.
    nonisolated let unreadable: Int

    init(folders: AppFolders) {
        self.folders = folders
        (looksAtLaunch, unreadable) = Self.load(folders)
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

    private static func load(_ folders: AppFolders) -> ([Look], Int) {
        let names: [String], folder: URL
        do {
            folder = try folders.savedLooks()
            names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") }
        } catch {
            Log.error(.looks, "saved looks unusable", ["error": "\(error)"])
            return ([], 0)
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
        return (looks, unreadable)
    }
}
