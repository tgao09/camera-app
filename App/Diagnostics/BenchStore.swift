import CamCore
import Foundation

/// Everything the test bench knows, saved after every step. A crash is one of the things it is meant to find.
struct BenchFile: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version = currentVersion
    /// Results from another iOS build say little about this one.
    var iosBuild = DeviceInfo.iosBuild
    var startedAt: Date?                // nil = never begun
    var finishedAt: Date?
    var keepsClips = true
    /// The check that is on right now. Still set at launch: the app closed during it.
    var running: Int?
    var checks: [BenchCheckResult] = []
    var takes: [BenchTake] = []
    var trials: [LayoutTrial] = []

    func result(of id: Int) -> BenchCheckResult? { checks.first { $0.id == id } }

    mutating func put(_ result: BenchCheckResult) {
        checks.removeAll { $0.id == result.id }
        checks.append(result)
        checks.sort { $0.id < $1.id }
    }

    /// Before a check runs, also for the second time.
    mutating func forget(_ id: Int) {
        checks.removeAll { $0.id == id }
        takes.removeAll { $0.check == id }
        trials.removeAll { $0.check == id }
    }
}

/// Reads and writes `bench.json`. Writes happen in order on a queue of their own.
final class BenchStore: Sendable {
    private let folders: AppFolders
    private let queue = DispatchQueue(label: "procam.bench", qos: .userInitiated)

    init(folders: AppFolders) { self.folders = folders }

    /// nil = nothing usable is there, or it is from another iOS build.
    func load() -> BenchFile? {
        do {
            let url = try file()
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let found = try decoder.decode(BenchFile.self, from: Data(contentsOf: url))
            return found.iosBuild == DeviceInfo.iosBuild ? found : nil
        } catch {
            Log.error(.bench, "bench file unreadable", ["error": "\(error)"])
            return nil
        }
    }

    /// Returns when it is on disk, so that a crash right afterwards can't lose it.
    func save(_ content: BenchFile) async {
        await withCheckedContinuation { done in
            queue.async {
                do {
                    let encoder = JSONEncoder()
                    encoder.dateEncodingStrategy = .iso8601
                    encoder.nonConformingFloatEncodingStrategy = .throw
                    try encoder.encode(content).write(to: self.file(), options: .atomic)
                } catch {
                    Log.error(.bench, "bench file not saved", ["error": "\(error)"])
                }
                done.resume()
            }
        }
    }

    private func file() throws -> URL { try folders.benchFile() }
}
