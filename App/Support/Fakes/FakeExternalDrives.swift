import CamCore
import Foundation
import Synchronization

/// A port without a drive, until a test plugs one in. The drive is a folder, which disappears while it is unplugged.
final class FakeExternalDrives: ExternalDriveProviding {
    static let drive = ExternalDrive(id: "fake", name: "Fake SSD", freeBytes: 500_000_000_000, totalBytes: 1_000_000_000_000)

    let folder: URL
    private let broadcaster: Broadcaster<ExternalDriveState>
    private let answer: ExternalDriveState.Access
    private let count = Mutex(0)
    private let openPlaces = Mutex(0)

    /// `answer` is what the person says when iOS asks.
    init(access: ExternalDriveState.Access = .notAsked, answer: ExternalDriveState.Access = .allowed) {
        self.answer = answer
        folder = URL.temporaryDirectory.appending(path: "FakeSSD-\(UUID().uuidString)", directoryHint: .isDirectory)
        broadcaster = Broadcaster(ExternalDriveState(access: access))
    }

    var state: ExternalDriveState { broadcaster.value }
    func states() -> AsyncStream<ExternalDriveState> { broadcaster.stream() }
    func refresh() {}
    func requestAccess() async { broadcaster.update { if $0.access == .notAsked { $0.access = answer } } }

    /// Places opened and not yet closed.
    var openCount: Int { openPlaces.withLock { $0 } }

    func plugIn(_ drive: ExternalDrive = drive) throws {
        if FileManager.default.fileExists(atPath: hidden.path) {
            try FileManager.default.moveItem(at: hidden, to: folder)
        } else {
            try FileManager.default.createDirectory(at: dcim, withIntermediateDirectories: true)
        }
        broadcaster.update { $0.drive = drive }
    }

    func unplug() throws {
        try FileManager.default.moveItem(at: folder, to: hidden)
        broadcaster.update { $0.drive = nil }
    }

    func setFree(_ bytes: Int64?) { broadcaster.update { $0.drive?.freeBytes = bytes } }

    private var hidden: URL { folder.appendingPathExtension("unplugged") }
    private var dcim: URL { folder.appending(path: "DCIM/100APPLE", directoryHint: .isDirectory) }

    func nextMovie() async throws -> DriveFile {
        guard let drive = state.drive else { throw DriveError.notConnected }
        let number = count.withLock { count in
            count += 1
            return count
        }
        openPlaces.withLock { $0 += 1 }
        let name = "IMG_" + String(format: "%04d", number) + ".MOV"
        return DriveFile(driveID: drive.id, driveName: drive.name, url: dcim.appending(path: name, directoryHint: .notDirectory))
    }

    func bookmark(of url: URL) async -> Data? { Data(url.path.utf8) }

    func reopen(_ file: DriveFile) async -> URL? {
        guard state.drive?.id == file.driveID, FileManager.default.fileExists(atPath: file.url.path) else { return nil }
        openPlaces.withLock { $0 += 1 }
        return file.url
    }

    func close(_ url: URL) { openPlaces.withLock { $0 -= 1 } }
}
