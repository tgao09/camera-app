import AVFoundation
import CamCore
import Foundation
import Synchronization
import UIKit

extension VideoCodec {
    var isProRes: Bool { self != .hevc10 }

    var avCodec: AVVideoCodecType {
        switch self {
        case .proRes422HQ: .proRes422HQ
        case .proRes422: .proRes422
        case .proRes422LT: .proRes422LT
        case .proResRAW: .proResRAW
        case .hevc10: .hevc
        }
    }
}

/// What both recorders check before a take and do after it.
enum TakeRules {
    /// A crash or a pulled cable keeps every full fragment. Apple asks for at least 10 seconds on a drive.
    static func fragmentInterval(for url: URL) -> CMTime {
        CMTime(seconds: isInsidePhone(url) ? 2 : 10, preferredTimescale: 600)
    }

    /// How long a file on a drive may take to close. Without the drive, iOS might never answer, and the camera would wait forever.
    static let drivePatience = Duration.seconds(20)

    static func check(_ plan: TakePlan, url: URL, storage: ProStorage) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { throw RecordError.fileExists }
        guard plan.usesProStorage else {
            // Fine on a drive (WP-52). Inside the phone such a take would stop within seconds.
            if plan.mode.codec.isProRes, isInsidePhone(url) { throw RecordError.needsProStorage }
            return
        }
        let state = storage.state
        guard state.status == .ready else { throw RecordError.storageNotReady(state.status) }
        guard state.remainingBytes >= 0 else { throw RecordError.storageNotReady(.error) }
    }

    /// True when the file goes to the volume that also holds the app's own folder.
    static func isInsidePhone(_ url: URL) -> Bool {
        func volume(_ folder: URL) -> (any NSObjectProtocol)? {
            (try? folder.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier
        }
        guard let target = volume(url.deletingLastPathComponent()), let own = volume(.temporaryDirectory) else { return false }
        return target.isEqual(own)
    }

    /// 0 when there is no file.
    static func fileBytes(_ url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Logs the finished take, and keeps its data rate for the "min left" text if the take is good.
    static func finished(_ result: TakeResult, failure: RecordError?, settings: SettingsStore) {
        let values: [String: any Sendable] = [
            "mode": result.plan.mode.settingsKey, "reason": result.endReason, "seconds": result.durationSeconds,
            "frames": result.videoFrames, "dropped": result.droppedFrames, "failedAppends": result.failedAppends,
            "bytes": result.bytes,
        ]
        guard failure == nil else { return Log.error(.record, "take failed", values) }
        Log.info(.record, "take finished", values)
        // The file's fixed parts would distort the rate of a very short take.
        guard result.durationSeconds >= 1, result.bytes > 0 else { return }
        // The rate of a baked take isn't that of the mode's clean ones.
        guard !result.plan.bakesLook else { return }
        // Missing frames would make the rate look too low, and the time left too long.
        guard result.droppedFrames * 50 <= result.videoFrames else { return }
        settings.update {
            $0.bytesPerSecond[result.plan.mode.settingsKey] = Double(result.bytes) / result.durationSeconds
        }
    }
}

/// Asks iOS for time to close the file when the app goes to the background.
@MainActor final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    static func begin(_ name: String) -> BackgroundTime {
        let time = BackgroundTime()
        time.id = UIApplication.shared.beginBackgroundTask(withName: name) {
            // iOS calls this on the main thread, and ends the app if the task is still open afterwards.
            MainActor.assumeIsolated {
                Log.error(.record, "background time ran out", ["task": name])
                time.end()
            }
        }
        return time
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Resumes a continuation once, however many callbacks and exceptions arrive.
final class ResumeOnce: Sendable {
    private let continuation: Mutex<CheckedContinuation<Void, Never>?>
    init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = Mutex(continuation) }

    func resume() {
        let waiting = continuation.withLock { continuation in
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume()
    }

    func resume(after time: Duration) {
        Task {
            try? await Task.sleep(for: time)
            resume()
        }
    }
}
