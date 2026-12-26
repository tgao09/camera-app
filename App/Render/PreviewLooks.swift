import CamCore
import Foundation
import Metal
import UIKit

/// Keeps the look renderer ready for what the preview draws, and decides what to show while it isn't.
/// `@unchecked Sendable`: every variable is guarded by `lock`.
final class PreviewLooks: @unchecked Sendable {
    enum Outcome {
        case drawn
        case keepLastPicture
        /// `problem` is set the first time this look fails.
        case normalView(problem: String?)
    }

    private struct Request: Equatable {
        let renderer: any LookRendering
        let look: Look
        let width: Int
        let height: Int
        let colour: FrameColour

        static func == (a: Request, b: Request) -> Bool { a.fits(b) && a.look == b.look }
        /// The same apart from the look, so the older look can stay on screen until the new one is ready.
        func fits(_ other: Request) -> Bool {
            renderer === other.renderer && width == other.width && height == other.height && colour == other.colour
        }
    }

    /// How long the last picture stays on screen while a look isn't ready.
    static let patience = 0.5

    private let queue = DispatchQueue(label: "procam.preview.prepare", qos: .userInitiated)
    private let lock = NSLock()
    private var wanted: Request?        // the newest one that isn't prepared yet
    private var prepared: Request?
    private var failed: Request?        // its prepare threw `failure`, which is nil once it was reported
    private var failure: (any Error)?
    private var reported: Request?      // the last one whose drawing failed
    private var isPreparing = false
    private var busySince: Double?
    private var observer: (any NSObjectProtocol)?       // only set in init

    init() {
        // iOS refuses GPU work in the background, so a look that failed there deserves another try.
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            lock.withLock {
                self.forgetFailures()
                // The renderer may have failed after the last frame that could have said so.
                self.prepared = nil
            }
        }
    }

    deinit { observer.map(NotificationCenter.default.removeObserver) }

    /// Call it for a frame without a look, so the next look gets its full time to become ready, and one that failed
    /// gets another try when it is chosen again.
    func rest() {
        lock.withLock {
            busySince = nil
            forgetFailures()
        }
    }

    /// Call it with `lock` held.
    private func forgetFailures() {
        // A renderer that failed while drawing may need a new prepare.
        if reported != nil { prepared = nil }
        failed = nil
        failure = nil
        reported = nil
    }

    /// Draws the look into `output`, or says what to show instead. After anything but `.drawn`, throw the command
    /// buffer away, because it may hold half of the look. `now` is in seconds.
    func encode(_ look: Look, with renderer: any LookRendering, colour: FrameColour,
                luma: any MTLTexture, chroma: any MTLTexture, output: any MTLTexture,
                commandBuffer: any MTLCommandBuffer, frameIndex: Int, now: Double) -> Outcome {
        let request = Request(renderer: renderer, look: look, width: output.width, height: output.height, colour: colour)
        guard let canDraw = ask(for: request) else { return .normalView(problem: takeProblem()) }
        guard canDraw else { return waiting(now: now) }
        do {
            try renderer.encodeLive(commandBuffer, luma: luma, chroma: chroma, output: output, frameIndex: frameIndex)
            lock.withLock { busySince = nil }
            return .drawn
        } catch is LookBusy {
            return waiting(now: now)
        } catch {
            return .normalView(problem: report(error, for: request))
        }
    }

    /// Starts a prepare if one is needed. nil: this look can't be prepared, so don't try again.
    private func ask(for request: Request) -> Bool? {
        let (answer, starts): (Bool?, Bool) = lock.withLock {
            if failed == request { return (nil, false) }
            failed = nil
            failure = nil
            guard prepared != request else {
                wanted = nil
                return (true, false)
            }
            wanted = request
            let starts = !isPreparing
            isPreparing = true
            return (prepared?.fits(request) ?? false, starts)
        }
        if starts { queue.async { self.prepareNewest() } }
        return answer
    }

    /// Prepares until nothing new is wanted. While a slider moves, the values in between are left out.
    private func prepareNewest() {
        while true {
            let next: Request? = lock.withLock {
                guard let request = wanted, request != prepared, request != failed else {
                    wanted = nil
                    isPreparing = false
                    return nil
                }
                wanted = nil
                // Until it is done, only frames of the same shape may use what the renderer holds.
                if let prepared, !prepared.fits(request) { self.prepared = nil }
                return request
            }
            guard let next else { return }
            do {
                try next.renderer.prepareLive(width: next.width, height: next.height, look: next.look, colour: next.colour)
                lock.withLock { prepared = next }
            } catch is LookBusy {
                // Not a failure: the next frame asks again.
                lock.withLock { prepared = nil }
            } catch {
                lock.withLock {
                    prepared = nil
                    failed = next
                    failure = error
                }
            }
        }
    }

    /// The message of a failed prepare, once.
    private func takeProblem() -> String? {
        lock.withLock {
            guard let error = failure else { return nil }
            failure = nil
            return Self.message(error)
        }
    }

    private func report(_ error: any Error, for request: Request) -> String? {
        lock.withLock {
            guard reported != request else { return nil }
            reported = request
            return Self.message(error)
        }
    }

    private static func message(_ error: any Error) -> String {
        "The look can't be shown: \(error.localizedDescription)"
    }

    private func waiting(now: Double) -> Outcome {
        lock.withLock {
            let since = busySince ?? now
            busySince = since
            return now - since < Self.patience ? .keepLastPicture : .normalView(problem: nil)
        }
    }
}
