import CamCore
import Foundation

/// A take as the library shows it, and as the finishing queue gets it.
struct LibraryTake: Identifiable, Hashable, Sendable {
    /// The clean take, or a finished copy when the clean take was deleted. With `drive` set there is no file here:
    /// it is only the place it would have on the phone.
    var movie: URL
    var isCleanTake = true
    var sidecar: URL?
    var copies: [URL] = []          // the other finished copies
    var plan: TakePlan?             // nil = the details are missing
    var result: TakeResult?
    var date: Date
    var day: String                 // the folder's name, "2026-12-26"
    var bytes: Int64                // of everything, copies too
    var drive: DriveFile?           // nil = the movie is on the phone

    var id: URL { movie }
    /// Everything that deleting the take removes.
    var files: [URL] { [movie] + copies + (sidecar.map { [$0] } ?? []) }
    /// "beach", or the file's name while tony hasn't given one.
    var title: String {
        let title = TakeTitle.title(of: movie.lastPathComponent)
        return title.isEmpty ? movie.deletingPathExtension().lastPathComponent : title
    }
}

/// A take whose details have no ending: the app died during it, or its file couldn't be closed.
struct UnfinishedTake: Sendable {
    var record: TakeSidecar
    var sidecar: URL
    var movie: URL?                 // nil = there is no file
}

/// How a take without an ending may be marked.
enum TakeEnds {
    static let noFile = "error: no file"
    static let unreadable = "error: unreadable"
    static let tooShort = "error: shorter than a second"
    static let notOnDrive = "error: not found on the drive"
}

/// The place of a new take.
struct TakePlace: Sendable {
    var record: TakeSidecar
    var movie: URL
    var sidecar: URL
    /// The details couldn't be written. The take may run all the same.
    var problem: String?
}

/// What the take flow asks the phone. Tests put their own answers here.
struct TakeTools: Sendable {
    /// Free space for files outside Pro Video Storage. nil = iOS doesn't say.
    var freeBytes: @Sendable () -> Int64? = { DeviceInfo.freeBytes() }
    /// Opens a movie and measures it.
    var inspect: @Sendable (URL) async throws -> MovieFacts = { try await MovieFacts(of: $0) }
}

/// Everything about takes that touches the disk, one call after the other and never on the main thread.
/// It never deletes or replaces a movie, except in `delete`, which only the library's button calls.
actor TakeStore {
    private let folders: AppFolders

    init(folders: AppFolders) { self.folders = folders }

    // MARK: One take

    /// Picks the name and writes the details without an ending, so a crash leaves a trace, and so the name is taken.
    /// `drive` is the movie's place on a drive. The details stay on the phone in any case.
    func open(_ draft: TakeSidecar, on drive: DriveFile? = nil) throws -> TakePlace {
        excludeFromBackup()
        let folder = try folders.takes(on: draft.startedAt)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let name = TakeName.next(.video, in: names, at: draft.startedAt, stop: draft.plan.stop)
        var record = draft
        record.plan.fileName = name.take(TakeKind(draft.plan.mode.source, bakesLook: draft.plan.bakesLook))
        record.drive = drive
        var place = TakePlace(record: record, movie: drive?.url ?? Self.file(record.plan.fileName, in: folder),
                              sidecar: Self.file(name.sidecar, in: folder))
        do {
            try record.jsonData().write(to: place.sidecar, options: .withoutOverwriting)
        } catch {
            // A take without details is worth more than no take.
            Log.error(.files, "take details not written", ["error": "\(error)"])
            place.problem = error.localizedDescription
        }
        return place
    }

    func save(_ record: TakeSidecar, to sidecar: URL) throws {
        try record.jsonData().write(to: sidecar, options: .atomic)
    }

    func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

    /// The files are huge, so they stay out of iCloud and computer backups. iOS forgets this when the folder is deleted,
    /// so it is set before every take.
    func excludeFromBackup() {
        do {
            var folder = try folders.allTakes()
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
        } catch {
            Log.error(.files, "takes not excluded from backups", ["error": "\(error)"])
        }
    }

    // MARK: The library

    /// Every take, newest first, and those whose details have no ending.
    /// A folder that can't be read is left out, and `problem` says so.
    func scan() throws -> (takes: [LibraryTake], unfinished: [UnfinishedTake], problem: String?) {
        let all = try folders.allTakes()
        var takes: [LibraryTake] = [], unfinished: [UnfinishedTake] = [], problem: String?
        for folder in try contents(of: all).filter(\.hasDirectoryPath)
            .sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
            let names: [String]
            do { names = try contents(of: folder).map(\.lastPathComponent) } catch {
                Log.error(.files, "folder not listed", ["folder": folder.lastPathComponent, "error": "\(error)"])
                problem = error.localizedDescription
                continue
            }
            let found = TakeFiles.sorted(names), firstOfDay = takes.count
            var hasDriveTakes = false
            for files in found {
                let sidecar = files.sidecar.map { Self.file($0, in: folder) }
                let record = sidecar.flatMap(read)
                takes.append(item(files, record: record, sidecar: sidecar, in: folder))
                if files.isCleanTake, let sidecar, let record, Self.isWorthATry(record) {
                    unfinished.append(UnfinishedTake(record: record, sidecar: sidecar, movie: Self.file(files.movie, in: folder)))
                }
            }
            // Details that no movie belongs to.
            let known = Set(found.compactMap(\.sidecar))
            for name in names where name.hasSuffix(".json") && !known.contains(name) && TakeName(fileName: name)?.series == .video {
                let sidecar = Self.file(name, in: folder)
                guard let record = read(sidecar) else { continue }
                if let take = Self.driveTake(record, sidecar: sidecar) {
                    takes.append(take)
                    hasDriveTakes = true
                }
                if record.drive != nil ? Self.isWorthATry(record) : !record.isFinished {
                    unfinished.append(UnfinishedTake(record: record, sidecar: sidecar, movie: nil))
                }
            }
            // By number, like `TakeFiles.sorted`: the dates are only kept to the second.
            if hasDriveTakes { takes[firstOfDay...].sort { Self.number($0) > Self.number($1) } }
        }
        return (takes, unfinished, problem)
    }

    /// One take, read again from the disk. nil = it isn't there any more.
    func item(for movie: URL) -> LibraryTake? {
        let folder = movie.deletingLastPathComponent()
        guard let names = try? contents(of: folder).map(\.lastPathComponent),
              let files = TakeFiles.sorted(names).first(where: { $0.movie == movie.lastPathComponent }) else { return nil }
        let sidecar = files.sidecar.map { Self.file($0, in: folder) }
        return item(files, record: sidecar.flatMap(read), sidecar: sidecar, in: folder)
    }

    private static func number(_ take: LibraryTake) -> Int { TakeName(fileName: take.movie.lastPathComponent)?.number ?? 0 }

    /// A take on a drive, as its details describe it. nil = it isn't one, or it left nothing to look for.
    nonisolated static func driveTake(_ record: TakeSidecar, sidecar: URL) -> LibraryTake? {
        guard let drive = record.drive, isWorthATry(record) || record.result?.hasPicture == true else { return nil }
        let folder = sidecar.deletingLastPathComponent()
        return LibraryTake(movie: file(record.plan.fileName, in: folder), sidecar: sidecar, plan: record.plan,
                           result: record.result, date: record.startedAt, day: folder.lastPathComponent,
                           bytes: record.result?.bytes ?? 0, drive: drive)
    }

    /// Returns the new place of the movie. The details and the finished copies keep their names: the number connects them.
    func rename(_ take: LibraryTake, to title: String) throws -> URL {
        let folder = take.movie.deletingLastPathComponent()
        let name = TakeTitle.renaming(take.movie.lastPathComponent, to: title)
        guard name != take.movie.lastPathComponent else { return take.movie }
        let new = Self.file(name, in: folder)
        try FileManager.default.moveItem(at: take.movie, to: new)       // throws if the name is taken
        // Only a note for people. The app finds the movie by its number.
        if take.isCleanTake, let sidecar = take.sidecar, var record = read(sidecar) {
            record.plan.fileName = name
            record.result?.plan.fileName = name
            do { try save(record, to: sidecar) } catch {
                Log.error(.files, "new name not noted", ["error": "\(error)"])
            }
        }
        return new
    }

    /// The look a clean take is shown and exported with. The movie isn't touched.
    func setLook(_ look: Look?, of take: LibraryTake) throws {
        guard take.isCleanTake, let sidecar = take.sidecar, var record = read(sidecar) else { throw CocoaError(.fileNoSuchFile) }
        record.plan.look = look
        record.result?.plan.look = look
        try save(record, to: sidecar)
    }

    /// Only for the delete button. The details go last, so a failure in between leaves a take that can still be seen.
    func delete(_ files: [URL]) throws {
        for file in files where exists(file) { try FileManager.default.removeItem(at: file) }
        Log.info(.files, "deleted by hand", ["files": files.map(\.lastPathComponent).joined(separator: ", ")])
    }

    // MARK: Pieces

    /// Also a take that had no file at an earlier launch and has one now, or whose file couldn't be opened then.
    private static func isWorthATry(_ record: TakeSidecar) -> Bool {
        guard let result = record.result else { return true }
        return [TakeEnds.noFile, TakeEnds.notOnDrive, TakeResult.driveLost].contains(result.endReason)
            || result.endReason.hasPrefix(TakeEnds.unreadable)
    }

    private func item(_ files: TakeFiles, record: TakeSidecar?, sidecar: URL?, in folder: URL) -> LibraryTake {
        let movie = Self.file(files.movie, in: folder)
        let copies = files.copies.map { Self.file($0, in: folder) }
        let changed = try? movie.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        return LibraryTake(movie: movie, isCleanTake: files.isCleanTake, sidecar: sidecar, copies: copies,
                           plan: record?.plan, result: record?.result, date: record?.startedAt ?? changed ?? .distantPast,
                           day: folder.lastPathComponent,
                           bytes: ([movie] + copies).reduce(0) { $0 + TakeRules.fileBytes($1) })
    }

    private func read(_ sidecar: URL) -> TakeSidecar? {
        do { return try TakeSidecar(jsonData: Data(contentsOf: sidecar)) } catch {
            Log.warning(.files, "take details unreadable", ["file": sidecar.lastPathComponent, "error": "\(error)"])
            return nil
        }
    }

    private func contents(of folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                                    options: .skipsHiddenFiles)
    }

    private static func file(_ name: String, in folder: URL) -> URL {
        folder.appending(path: name, directoryHint: .notDirectory)
    }
}
