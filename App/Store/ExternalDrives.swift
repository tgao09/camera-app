@preconcurrency import AVFoundation
import CamCore
import Foundation
import UIKit

struct ExternalDrive: Sendable, Equatable, Identifiable {
    var id: String
    var name: String
    var freeBytes: Int64?           // nil = iOS can't tell
    var totalBytes: Int64?
    var warnings: [DriveWarning] = []
}

struct ExternalDriveState: Sendable, Equatable {
    enum Access: String, Sendable { case notAsked, denied, allowed }
    var isSupported = true
    var access = Access.notAsked
    /// The connected drive, also without permission to use it.
    var drive: ExternalDrive?

    var isUsable: Bool { drive != nil && access == .allowed }
}

enum DriveError: LocalizedError {
    case notConnected, noName, system(any Error)

    var errorDescription: String? {
        switch self {
        case .notConnected: "The drive isn’t connected."
        case .noName: "The drive gave no place for the take."
        case .system(let error): "The drive can’t be used. \(error.localizedDescription)"
        }
    }
}

/// The drive on the USB-C port.
protocol ExternalDriveProviding: AnyObject, Sendable {
    var state: ExternalDriveState { get }
    func states() -> AsyncStream<ExternalDriveState>
    /// Reads the free space again. Returns at once.
    func refresh()
    /// iOS asks the person the first time only.
    func requestAccess() async
    /// A place for the next movie, open for writing. Every place needs one `close`.
    func nextMovie() async throws -> DriveFile
    /// Something that finds the file again after the drive was away. The file has to exist.
    func bookmark(of url: URL) async -> Data?
    /// Finds the movie of an earlier take and opens it. nil = it isn't on this drive. Needs a `close` as well.
    func reopen(_ file: DriveFile) async -> URL?
    func close(_ url: URL)
}

/// `@unchecked Sendable`: every variable is only used on `queue`, where a slow drive holds up nothing else.
final class ExternalDrives: ExternalDriveProviding, @unchecked Sendable {
    private let session: AVExternalStorageDeviceDiscoverySession?
    private let queue = DispatchQueue(label: "procam.drive", qos: .utility)
    private let broadcaster: Broadcaster<ExternalDriveState>
    private var observation: NSKeyValueObservation?
    /// The drive in use and its id, kept while it is connected. iOS may fail to read a drive's name and id at any time,
    /// and that must not look like another drive.
    private var current: (device: AVExternalStorageDevice, id: String, name: String)?
    /// Only for places that iOS really opened, because each open needs exactly one close.
    private var opened: [URL] = []

    init() {
        session = AVExternalStorageDeviceDiscoverySession.isSupported ? AVExternalStorageDeviceDiscoverySession.shared : nil
        broadcaster = Broadcaster(ExternalDriveState(isSupported: session != nil))
        guard let session else { return }
        observation = session.observe(\.externalStorageDevices) { [weak self] _, _ in self?.refresh() }
        // The permission can change in Settings.
        _ = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                                   queue: nil) { [weak self] _ in self?.refresh() }
        refresh()
    }

    var state: ExternalDriveState { broadcaster.value }
    func states() -> AsyncStream<ExternalDriveState> { broadcaster.stream() }
    func refresh() { queue.async { self.read() } }

    private func findDevice() {
        let listed = session?.externalStorageDevices.filter(\.isConnected) ?? []
        if let known = current, known.device.isConnected,
           listed.contains(where: { $0 == known.device || $0.uuid == nil || $0.uuid?.uuidString == known.id }) { return }
        current = listed.first.map {
            let name = $0.displayName ?? "SSD"
            return ($0, $0.uuid?.uuidString ?? name, name)
        }
    }

    private func read() {
        guard session != nil else { return }
        let old = broadcaster.value
        var new = ExternalDriveState()
        new.access = Self.access(AVExternalStorageDevice.authorizationStatus)
        findDevice()
        new.drive = current.map { Self.describe($0.device, id: $0.id, name: $0.name) }
        guard new != old else { return }
        broadcaster.send(new)
        if new.drive?.id != old.drive?.id || new.access != old.access {
            Log.info(.storage, "drive", [
                "connected": new.drive != nil, "access": new.access.rawValue, "free": new.drive?.freeBytes ?? -1,
                "total": new.drive?.totalBytes ?? -1,
                "warnings": new.drive?.warnings.map(\.rawValue).joined(separator: ",") ?? "",
            ])
        }
    }

    private static func access(_ status: AVAuthorizationStatus) -> ExternalDriveState.Access {
        switch status {
        case .authorized: .allowed
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    private static func describe(_ device: AVExternalStorageDevice, id: String, name: String) -> ExternalDrive {
        // -1 = iOS couldn't read it.
        func bytes(_ size: Int) -> Int64? { size < 0 ? nil : Int64(size) }
        let warnings = device.reasonsNotRecommendedForCaptureUse.map { reason -> DriveWarning in
            switch reason {
            case .encrypted: .encrypted
            case .unsupportedFileSystem: .fileSystem
            case .slowWritingSpeed: .slow
            case .unknownWritingSpeed: .unknownSpeed
            default: .other
            }
        }
        return ExternalDrive(id: id, name: name, freeBytes: bytes(device.freeSize),
                             totalBytes: bytes(device.totalSize), warnings: Set(warnings).sorted { $0.rawValue < $1.rawValue })
    }

    /// Developers report that iOS doesn't always call back, so the status is watched too.
    func requestAccess() async {
        guard session != nil, AVExternalStorageDevice.authorizationStatus == .notDetermined else { return refresh() }
        await withCheckedContinuation { continuation in
            let done = ResumeOnce(continuation)
            AVExternalStorageDevice.requestAccess { @Sendable granted in
                Log.info(.storage, "drive permission", ["granted": granted])
                done.resume()
            }
            Task {
                for _ in 0..<240 where AVExternalStorageDevice.authorizationStatus == .notDetermined {
                    try? await Task.sleep(for: .milliseconds(500))
                }
                done.resume()
            }
        }
        await onQueue { self.read() }
    }

    func nextMovie() async throws -> DriveFile {
        let made: Result<DriveFile, DriveError> = await onQueue {
            self.findDevice()
            guard let (device, id, name) = self.current else { return .failure(.notConnected) }
            do {
                // The call throws a Swift error by itself, so it goes through as a Result.
                let urls = try ObjC.catching("nextAvailableURLs") {
                    Result { try device.nextAvailableURLs(withPathExtensions: ["mov"]) }
                }.get()
                guard let url = urls.first else { return .failure(.noName) }
                self.open(url)
                return .success(DriveFile(driveID: id, driveName: name, url: url))
            } catch {
                Log.error(.storage, "drive gave no place", ["error": "\(error)"])
                return .failure(.system(error))
            }
        }
        return try made.get()
    }

    func bookmark(of url: URL) async -> Data? {
        await onQueue {
            do { return try url.bookmarkData() } catch {
                Log.warning(.storage, "no bookmark for the drive's file", ["error": "\(error)"])
                return nil
            }
        }
    }

    func reopen(_ file: DriveFile) async -> URL? {
        await onQueue {
            var candidates: [URL] = []
            if let bookmark = file.bookmark {
                var isStale = false
                do { candidates.append(try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale)) } catch {
                    Log.warning(.storage, "bookmark not resolved", ["error": "\(error)"])
                }
            }
            // Every drive has a DCIM/100APPLE/IMG_0001.MOV, so the plain path only counts on the same one.
            self.findDevice()
            if self.current?.id == file.driveID { candidates.append(file.url) }
            for url in candidates {
                self.open(url)
                if FileManager.default.fileExists(atPath: url.path) { return url }
                self.shut(url)
            }
            return nil
        }
    }

    func close(_ url: URL) { queue.async { self.shut(url) } }

    private func open(_ url: URL) {
        if url.startAccessingSecurityScopedResource() { opened.append(url) } else {
            Log.warning(.storage, "iOS didn't open the drive's file for the app")
        }
    }

    private func shut(_ url: URL) {
        guard let index = opened.firstIndex(of: url) else { return }
        // The stored one, because only that carries the permission.
        opened.remove(at: index).stopAccessingSecurityScopedResource()
    }

    private func onQueue<Value: Sendable>(_ body: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in queue.async { continuation.resume(returning: body()) } }
    }
}
