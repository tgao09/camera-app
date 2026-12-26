import CamCore
import Foundation

/// The disk side of the queue: its file, the unfinished copies, and their names once they are complete.
/// `@unchecked Sendable`: `newest` is guarded by `lock`, everything else never changes.
final class FinishStore: @unchecked Sendable {
    /// Hidden, so the library and the Files app leave it out.
    private static let partialPrefix = ".finishing-"

    private let folders: AppFolders
    private let queue = DispatchQueue(label: "procam.finish.files", qos: .utility)
    private let lock = NSLock()
    private var newest: FinishQueue?

    init(folders: AppFolders) { self.folders = folders }

    /// At launch. A file that can't be read costs only the jobs, which can be added again in the library.
    func load() -> FinishQueue {
        do {
            let file = try folders.queueFile()
            guard FileManager.default.fileExists(atPath: file.path) else { return FinishQueue() }
            return try FinishQueue(jsonData: Data(contentsOf: file))
        } catch {
            Log.error(.finish, "queue unreadable, starting a new one", ["error": "\(error)"])
            return FinishQueue()
        }
    }

    /// Returns at once. The last one always wins.
    func save(_ value: FinishQueue) {
        lock.withLock { newest = value }
        queue.async { [self] in
            guard let value = lock.withLock({ () -> FinishQueue? in
                defer { newest = nil }
                return newest
            }) else { return }
            do { try value.jsonData().write(to: folders.queueFile(), options: .atomic) } catch {
                Log.error(.finish, "queue not saved", ["error": "\(error)"])
            }
        }
    }

    /// Returns when everything before it is on the disk.
    func flush() async { await onQueue {} }

    // MARK: Copies

    static func partial(of job: FinishJob, beside movie: URL) -> URL {
        movie.deletingLastPathComponent().appending(path: "\(partialPrefix)\(job.id.uuidString).mov", directoryHint: .notDirectory)
    }

    /// Removes what copies left behind when the app ended with them. Call it before the first copy of a launch.
    func removePartials() async {
        await onQueue { [folders] in
            do {
                let all = try folders.allTakes()
                for folder in try FileManager.default.contentsOfDirectory(at: all, includingPropertiesForKeys: nil)
                where folder.hasDirectoryPath {
                    for name in try FileManager.default.contentsOfDirectory(atPath: folder.path)
                    where name.hasPrefix(Self.partialPrefix) {
                        try FileManager.default.removeItem(at: folder.appending(path: name, directoryHint: .notDirectory))
                    }
                }
            } catch {
                Log.warning(.finish, "old unfinished copies not removed", ["error": "\(error)"])
            }
        }
    }

    /// Gives a complete copy its name, and returns it. It never replaces a file.
    func publish(_ partial: URL, look: Look, take: TakeName) async throws -> URL {
        try await onQueue {
            Result { () throws -> URL in
                let folder = partial.deletingLastPathComponent()
                let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
                let file = folder.appending(path: take.finished(lookID: look.id, existing: names), directoryHint: .notDirectory)
                try FileManager.default.moveItem(at: partial, to: file)
                return file
            }
        }.get()
    }

    func remove(_ partial: URL) async { await onQueue { try? FileManager.default.removeItem(at: partial) } }

    private func onQueue<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { done in queue.async { done.resume(returning: work()) } }
    }
}
