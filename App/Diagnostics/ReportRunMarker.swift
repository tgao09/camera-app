import Foundation

/// A small file that exists while the app is in use. If it is still there at launch, the last run didn't end cleanly.
///
/// iOS ends apps in the background without a word, so going to the background already counts as a clean stop,
/// and coming back writes the file again.
/// `@unchecked Sendable`: every `var` is only touched on `queue`.
final class RunMarker: @unchecked Sendable {
    struct Run: Codable, Hashable, Sendable {
        var startedAt = Date.now
        var version = AppInfo.version
        var build = AppInfo.build
    }

    private let folders: AppFolders
    private let queue = DispatchQueue(label: "procam.marker", qos: .utility)
    private var hasChecked = false
    private var crashed: Run?

    init(folders: AppFolders) { self.folders = folders }

    /// The first call also looks for a file from the last run.
    func begin() {
        queue.async {
            do {
                let file = try self.folders.runMarkerFile()
                if !self.hasChecked, FileManager.default.fileExists(atPath: file.path) {
                    // A file that can't be read still means a crash, perhaps in the middle of writing it.
                    self.crashed = (try? JSONDecoder().decode(Run.self, from: Data(contentsOf: file)))
                        ?? Run(startedAt: .distantPast, version: "unknown", build: "unknown")
                }
                self.hasChecked = true
                try JSONEncoder().encode(Run()).write(to: file, options: .atomic)
            } catch {
                Log.error(.app, "run marker not written", ["error": "\(error)"])
            }
        }
    }

    func end() { queue.async { self.remove() } }

    /// Blocks the caller. Only for the last moment before the app ends.
    func endNow() { queue.sync { remove() } }

    /// The run that crashed, or nil. Waits for the calls made before it.
    func crashedRun() async -> Run? {
        await withCheckedContinuation { done in queue.async { done.resume(returning: self.crashed) } }
    }

    private func remove() {
        do {
            let file = try folders.runMarkerFile()
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        } catch {
            Log.error(.app, "run marker not removed", ["error": "\(error)"])
        }
    }
}
