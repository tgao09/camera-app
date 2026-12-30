import CamCore
import Foundation
import Synchronization

/// Where one photo goes. Every file made from it shares the name.
struct PhotoPlace: Hashable, Sendable {
    let folder: URL
    let name: TakeName

    func photo(_ mode: PhotoMode) -> URL { folder.appending(path: name.photo(mode), directoryHint: .notDirectory) }
    var sidecar: URL { folder.appending(path: name.sidecar, directoryHint: .notDirectory) }
}

/// Names photos and writes them exactly as the system delivered them. Use one instance for the whole app:
/// it remembers the numbers of photos that aren't on disk yet.
final class PhotoFiles: Sendable {
    private let folders: AppFolders
    /// The highest number given out, by folder.
    private let highest = Mutex<[URL: Int]>([:])
    /// One change of a sidecar at a time. The viewer and the finisher both write them.
    private let changes = Mutex(())

    init(folders: AppFolders) { self.folders = folders }

    /// Call it when the shutter is pressed, before the photo exists. Otherwise two quick shots get the same name.
    /// A number that is never used stays free, which does no harm.
    func reserve(_ stop: FocalStop, at date: Date = .now) throws -> PhotoPlace {
        let folder = try folders.photos(on: date)
        return try highest.withLock { highest in
            let existing = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            var name = TakeName.next(.photo, in: existing, at: date, stop: stop)
            name.number = max(name.number, (highest[folder] ?? 0) + 1)
            highest[folder] = name.number
            return PhotoPlace(folder: folder, name: name)
        }
    }

    /// Writes the photo, then its sidecar. Not on the main thread: ProRAW files have up to 100 MB.
    /// The photo is whole or not there at all, and never replaces another file. A missing sidecar is logged.
    @discardableResult
    func save(_ photo: CapturedPhoto, at place: PhotoPlace, look: Look?, framing: FramingGuide? = nil, turn: ScreenTurn? = nil,
              wantsFinished: Bool) throws -> PhotoSidecar {
        let url = place.photo(photo.mode)
        let part = place.folder.appending(path: ".\(url.lastPathComponent).part", directoryHint: .notDirectory)
        do {
            try photo.fileData.write(to: part)
            try FileManager.default.moveItem(at: part, to: url)
        } catch {
            try? FileManager.default.removeItem(at: part)
            throw error
        }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let sidecar = PhotoSidecar(
            fileName: url.lastPathComponent, mode: photo.mode, stop: photo.stop, takenAt: photo.takenAt,
            width: photo.width, height: photo.height, requested: photo.requested, frame: photo.info,
            wasExposureChanged: photo.wasExposureChanged, whiteBalance: photo.whiteBalance, look: look, framing: framing, turn: turn,
            wantsFinished: wantsFinished, appBuild: "\(AppInfo.version) (\(AppInfo.build))", phoneModel: DeviceInfo.model,
            iosVersion: "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)")
        do {
            try sidecar.jsonData().write(to: place.sidecar, options: .atomic)
        } catch {
            // The photo itself is safe, so this isn't a failed save.
            Log.error(.files, "photo sidecar not written", ["file": sidecar.fileName, "error": "\(error)"])
        }
        return sidecar
    }

    /// Changes a sidecar in one step, and returns it as it is now. Throws when it is gone, which means that the photo was
    /// deleted, and never makes a new one. An error thrown by `change` leaves it as it was. Not on the main thread.
    @discardableResult
    func change(_ sidecar: URL, _ change: (inout PhotoSidecar) throws -> Void) throws -> PhotoSidecar {
        try changes.withLock { _ in
            let old = try PhotoSidecar(jsonData: Data(contentsOf: sidecar))
            var new = old
            try change(&new)
            if new != old { try new.jsonData().write(to: sidecar, options: .atomic) }
            return new
        }
    }

    /// Deletes a photo with everything that was made from it. The sidecar goes last, so what couldn't be deleted stays
    /// in the list. Not on the main thread.
    func delete(_ sidecar: URL) throws {
        try changes.withLock { _ in
            guard let photo = TakeName(fileName: sidecar.lastPathComponent) else { throw CocoaError(.fileNoSuchFile) }
            let folder = sidecar.deletingLastPathComponent()
            for file in try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            where TakeName(fileName: file) == photo && file != sidecar.lastPathComponent {
                try FileManager.default.removeItem(at: folder.appending(path: file, directoryHint: .notDirectory))
            }
            try FileManager.default.removeItem(at: sidecar)
        }
    }
}
