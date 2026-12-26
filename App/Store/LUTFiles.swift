import CamCore
import Foundation

struct LUTFileMissing: LocalizedError, Equatable {
    var errorDescription: String? { "The LUT's file is gone. Import it again." }
}

/// Finds the file of a cube look. "bundle:neutral709.cube" ships with the app, everything else was imported.
struct LUTFiles: Sendable {
    static let bundlePrefix = "bundle:"
    let folders: AppFolders

    func url(_ file: String) throws -> URL {
        // Only the last part counts: resources lie flat in the bundle, and a file name never leads out of the folder.
        let name = URL(filePath: file.hasPrefix(Self.bundlePrefix) ? String(file.dropFirst(Self.bundlePrefix.count)) : file)
            .lastPathComponent
        if file.hasPrefix(Self.bundlePrefix) {
            guard let url = Bundle.main.url(forResource: name, withExtension: nil) else { throw LUTFileMissing() }
            return url
        }
        let url = try folders.importedLUTs().appending(path: name, directoryHint: .notDirectory)
        guard FileManager.default.fileExists(atPath: url.path) else { throw LUTFileMissing() }
        return url
    }

    /// Reads the whole table, so never call it on the main thread.
    func cube(_ file: String) throws -> CubeFile { try CubeFile(data: Data(contentsOf: url(file))) }
}
