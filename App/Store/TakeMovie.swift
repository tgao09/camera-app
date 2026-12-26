import AVFoundation
import CamCore
import Foundation

/// What a movie file says about itself.
struct MovieFacts: Hashable, Sendable {
    var seconds: Double
    var frames: Int

    init(seconds: Double, frames: Int) {
        self.seconds = seconds
        self.frames = frames
    }

    /// Also opens a file that was never closed: the recorders write a complete piece every 2 seconds.
    init(of url: URL) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw RecordError.noFrames }
        let (range, rate) = try await track.load(.timeRange, .nominalFrameRate)
        let seconds = range.duration.seconds
        self.init(seconds: seconds.isFinite ? seconds : 0,
                  frames: seconds.isFinite ? Int((seconds * Double(rate)).rounded()) : 0)
    }
}
