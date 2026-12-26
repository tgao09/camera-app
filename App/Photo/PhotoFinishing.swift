import CoreGraphics
import Foundation

/// Makes finished pictures from RAW photos in the background. WP-32 builds it, `PhotoModel` talks to it.
/// A photo is named by the URL of its sidecar, and the sidecar on disk says what is still to be made: both sides change it
/// through `PhotoFiles.change`. A sidecar that is gone means a deleted photo, which is no error.
protocol PhotoFinishing: Sendable {
    /// Called once, right after launch. Also looks for photos that were left over.
    func start(report: @escaping @MainActor @Sendable (PhotoFinishEvent) -> Void)
    /// A new photo, or one that gets another look. It goes to the front of the line.
    func photoChanged(_ sidecar: URL)
}

/// The URL is always the one of the sidecar.
enum PhotoFinishEvent: Sendable {
    /// May come again after a pause.
    case started(URL)
    /// An upright picture for the screen, long before the file is ready.
    case preview(URL, CGImage)
    /// `finished` in the sidecar names the new file. Comes again when a half-size picture got its full size.
    case finished(URL)
    /// In plain words. The RAW file is unharmed.
    case failed(URL, String)
}
