import AVFoundation
import CamCore
import Foundation
import Synchronization
import UIKit

/// The space the person reserved in Settings for high data rates. Every app shares it.
/// `@unchecked Sendable`: `storage` and the variables are only used on `queue`, except `openSettings`, which needs the main thread.
final class ProStorage: ProStorageProviding, @unchecked Sendable {
    private let storage: AVProVideoStorage?
    private let queue = DispatchQueue(label: "procam.storage", qos: .utility)
    private let broadcaster: Broadcaster<ProStorageState>
    private var observation: NSKeyValueObservation?
    private var timer: (any DispatchSourceTimer)?
    private var takes = 0
    private let problem = Mutex<String?>(nil)

    init() {
        storage = AVProVideoStorage.shared      // nil = not on this phone
        // "Busy" until the first reading, which happens on `queue` so that it can't slow down the launch.
        broadcaster = Broadcaster(ProStorageState(status: storage == nil ? .unsupported : .busy,
                                                  initialBytes: 0, remainingBytes: 0))
        guard let storage else { return }
        observation = storage.observe(\.busyReasons) { [weak self] _, _ in self?.refresh() }
        // The person may come back from Settings with a new size.
        _ = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                                   queue: nil) { [weak self] _ in self?.refresh() }
        refresh()
    }

    var state: ProStorageState { broadcaster.value }
    var refillProblem: String? { problem.withLock { $0 } }
    func states() -> AsyncStream<ProStorageState> { broadcaster.stream() }

    /// The recorders call this around a take, which is read once a second.
    func takeStarted() {
        queue.async {
            self.takes += 1
            guard self.timer == nil, self.storage != nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(50))
            timer.setEventHandler { self.read() }     // `takeEnded` cancels it
            timer.resume()
            self.timer = timer
        }
    }

    func takeEnded() {
        queue.async {
            self.takes = max(0, self.takes - 1)
            if self.takes == 0 {
                self.timer?.cancel()
                self.timer = nil
            }
            self.read()
        }
    }

    /// Best effort: the space may end up smaller than reserved. Returns when iOS is done.
    func replenish() async {
        await withCheckedContinuation { continuation in
            let done = ResumeOnce(continuation)
            queue.async {
                guard let storage = self.storage else { return done.resume() }
                do {
                    try ObjC.catching("replenishCapacity") {
                        storage.replenishCapacity { remaining, error in
                            // -11897: not enough free space. For anything else, only the error underneath says something.
                            let cause = (error as NSError?).map(Self.describe)
                            self.problem.withLock { $0 = cause }
                            // iOS calls back on any queue.
                            self.queue.async {
                                if let cause {
                                    Log.warning(.storage, "refill failed", [
                                        "error": cause, "busy": self.storage.map(Self.busyReasons) ?? "",
                                    ])
                                } else {
                                    Log.info(.storage, "refilled", ["remaining": remaining])
                                }
                                self.read()
                                done.resume()
                            }
                        }
                    }
                } catch {
                    self.problem.withLock { $0 = "\(error)" }
                    done.resume()       // already logged
                }
            }
        }
    }

    private static func busyReasons(_ storage: AVProVideoStorage) -> String {
        storage.busyReasons.map(\.rawValue).sorted().joined(separator: ",")
    }

    /// The error and those underneath it: "AVFoundationErrorDomain -11800: ... < NSOSStatusErrorDomain -12780: ..."
    static func describe(_ error: NSError) -> String {
        var parts: [String] = [], next: NSError? = error
        while let error = next, parts.count < 5 {
            parts.append("\(error.domain) \(error.code): \(error.localizedFailureReason ?? error.localizedDescription)")
            next = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return parts.joined(separator: " < ")
    }

    @MainActor func openSettings() {
        guard let storage else { return }
        _ = try? ObjC.catching("openSettings") { storage.openSettings() }
    }

    private func refresh() { queue.async { self.read() } }

    private func read() {
        guard let storage else { return }
        let old = broadcaster.value
        let new = Self.state(initial: storage.initialCapacity, remaining: storage.remainingCapacity,
                             isBusy: !storage.busyReasons.isEmpty)
        guard new != old else { return }
        broadcaster.send(new)
        if new.status != old.status {
            Log.info(.storage, "Pro Video Storage", [
                "status": new.status.rawValue, "initial": new.initialBytes, "remaining": new.remainingBytes,
                "busy": Self.busyReasons(storage),
            ])
        }
    }

    /// 0 = the person reserved nothing, -1 = iOS couldn't read it.
    /// Busy comes first: while the space is being made or resized, its sizes mean nothing yet.
    static func state(initial: Int, remaining: Int, isBusy: Bool) -> ProStorageState {
        let status: ProStorageState.Status = if isBusy { .busy }
            else if initial == 0 { .notConfigured }
            else if initial < 0 { .error }
            else { .ready }
        return ProStorageState(status: status, initialBytes: Int64(initial), remainingBytes: Int64(remaining))
    }
}
