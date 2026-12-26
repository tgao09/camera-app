import CamCore
import Observation
import Synchronization
import UIKit

/// Holds the last picture over the screen while the camera changes between video and photo, and then lets it fade.
@MainActor @Observable final class ModeFade {
    struct Still: Identifiable {
        let id: Int
        let image: UIImage      // as large as the screen
    }
    private(set) var still: Still?

    /// Gets every frame, and only keeps one when it is asked to.
    @ObservationIgnored let grabber = FrameGrabber()
    @ObservationIgnored private let preview: any PreviewRendering
    @ObservationIgnored private var lastID = 0

    init(preview: any PreviewRendering) { self.preview = preview }

    /// `hasFrames` false: there is nothing to hold, so the change starts at once.
    func over(hasFrames: Bool, _ change: () async -> Void) async {
        lastID += 1
        let id = lastID
        if hasFrames, let renderer = preview as? PreviewRenderer, let frame = await grabber.next(within: .milliseconds(120)),
           let image = await renderer.picture(of: frame), id == lastID {
            still = Still(id: id, image: image)
        }
        await change()
        // The camera already sends its new frames. This is for the first of them to reach the screen.
        if still != nil { try? await Task.sleep(for: .milliseconds(100)) }
        // A later change takes over the picture of this one.
        if id == lastID { still = nil }
    }
}

/// Hands out single frames.
final class FrameGrabber: FrameConsumer {
    private struct Waiting {
        let id: UUID
        let caller: CheckedContinuation<CameraFrame?, Never>
    }
    private let waiting = Mutex<Waiting?>(nil)

    func consume(_ frame: CameraFrame) {
        guard frame.kind != .bayer12 else { return }        // not for the screen
        take()?.resume(returning: frame)
    }

    /// nil when no frame comes in time, or when someone else asks.
    func next(within patience: Duration) async -> CameraFrame? {
        let id = UUID()
        return await withCheckedContinuation { caller in
            let old = waiting.withLock { waiting in
                defer { waiting = Waiting(id: id, caller: caller) }
                return waiting
            }
            old?.caller.resume(returning: nil)
            Task { [weak self] in
                try? await Task.sleep(for: patience)
                self?.take(id)?.resume(returning: nil)
            }
        }
    }

    /// The one who waits, if it is still the one with this ID.
    private func take(_ id: UUID? = nil) -> CheckedContinuation<CameraFrame?, Never>? {
        waiting.withLock { waiting in
            guard let current = waiting, id == nil || id == current.id else { return nil }
            waiting = nil
            return current.caller
        }
    }
}
