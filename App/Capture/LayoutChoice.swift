import CamCore

/// Which outputs to try for a mode, best first.
enum LayoutChoice {
    static func order(for mode: CaptureMode) -> [CaptureLayout] {
        switch mode {
        case .photo: [.photo]
        case .video(let video):
            switch video.source {
            case .log2, .log2OpenGate: [.singleStream, .movieFile]
            case .rawOpenGate: [.rawDual, .movieFile]
            case .ownLogOpenGate: [.rawDual]        // no other layout delivers Bayer frames
            }
        }
    }

    /// What is left to try. Empty = the mode has no way to work on this phone and is hidden.
    /// When a mode has a second way and both failed, it starts over: the cause may be gone, and without its main
    /// mode the app would be useless until the next iOS update.
    static func candidates(for mode: CaptureMode, failed: Set<CaptureLayout>) -> [CaptureLayout] {
        let all = order(for: mode)
        let left = all.filter { !failed.contains($0) }
        return left.isEmpty && all.count > 1 ? all : left
    }

    static func isHidden(_ mode: CaptureMode, failed: Set<CaptureLayout>) -> Bool {
        candidates(for: mode, failed: failed).isEmpty
    }
}
