import CamCore
import Foundation
import QuartzCore

/// Where the picture sits in the view: as large as fits, centred, with black around it.
enum PreviewFit {
    /// In points. The edges land on whole pixels, so nothing blurs.
    static func rect(frame: CGSize, in bounds: CGSize, scale: CGFloat) -> CGRect {
        guard frame.width > 0, frame.height > 0, bounds.width > 0, bounds.height > 0, scale > 0 else { return .zero }
        let factor = min(bounds.width / frame.width, bounds.height / frame.height) * scale
        let pixelWidth = (frame.width * factor).rounded(), pixelHeight = (frame.height * factor).rounded()
        return CGRect(x: ((bounds.width * scale - pixelWidth) / 2).rounded(.down) / scale,
                      y: ((bounds.height * scale - pixelHeight) / 2).rounded(.down) / scale,
                      width: pixelWidth / scale, height: pixelHeight / scale)
    }
}

/// The shape of the area the preview is drawn into.
struct PreviewArea: Equatable, Sendable {
    var size: CGSize            // points
    var scale: CGFloat          // pixels per point
    /// How far the camera's picture has to turn.
    var turn = ScreenTurn.homeRight

    var pixelSize: CGSize { CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded()) }

    /// Where a frame of this size stands, in points, once it is turned.
    func pictureRect(frame: CGSize) -> CGRect {
        PreviewFit.rect(frame: turn.isUpright ? CGSize(width: frame.height, height: frame.width) : frame, in: size, scale: scale)
    }
}

enum PreviewEvent: Sendable {
    /// Frames of a new size arrive, in pixels. The picture's rectangle has to be worked out again.
    case frameSize(CGSize)
    /// Something the person should read, in plain words.
    case problem(String)
}

/// A layer that wants the picture, and how to reach its view.
struct PreviewSurface {
    let layer: CAMetalLayer
    var area: PreviewArea
    /// Called on any queue.
    let notify: @Sendable (PreviewEvent) -> Void
}
