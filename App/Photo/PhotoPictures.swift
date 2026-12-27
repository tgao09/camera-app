import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import os

/// Pictures of saved photos for the screen, always upright. An actor, so that only one large file is open at a time.
actor PhotoPictures {
    /// Enough for zooming in on focus. A whole 48 MP picture would take 200 MB.
    static let longSide = 4096

    /// The small picture inside the file, which takes no developing.
    nonisolated static func small(from data: Data, longSide: Int = 320) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { picture($0, longSide: longSide, isMadeNew: false) }
    }

    nonisolated static func small(at url: URL, longSide: Int = 320) -> CGImage? {
        // Without copying the file into memory.
        (try? Data(contentsOf: url, options: .mappedIfSafe)).flatMap { small(from: $0, longSide: longSide) }
    }

    /// The real picture. For a RAW file that means iOS develops it in its own way. nil when nobody waits for it any more.
    func large(at url: URL, isRAW: Bool) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        // The finisher may be busy with another photo. The small picture has to do then.
        if isRAW, os_proc_available_memory() < 1_500_000_000 {
            Log.info(.files, "RAW not developed for the viewer, memory is short")
            return nil
        }
        // Of a RAW file, ImageIO may hand out the small preview inside it instead of the photo.
        if isRAW, let picture = developed(url) { return picture }
        return CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { Self.picture($0, longSide: Self.longSide, isMadeNew: true) }
    }

    /// Apple's own development, with its colors and its tone curve, the right way up.
    private func developed(_ url: URL) -> CGImage? {
        guard let raw = CIRAWFilter(imageURL: url) else { return nil }
        let side = max(raw.nativeSize.width, raw.nativeSize.height)
        guard side > 0 else { return nil }
        raw.scaleFactor = Float(min(1, Double(Self.longSide) / side))
        guard let image = raw.outputImage, !image.extent.isInfinite, let space = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
        return CIContext(options: [.cacheIntermediates: false]).createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: space)
    }

    private static func picture(_ source: CGImageSource, longSide: Int, isMadeNew: Bool) -> CGImage? {
        let options: [CFString: Any] = [
            isMadeNew ? kCGImageSourceCreateThumbnailFromImageAlways : kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceThumbnailMaxPixelSize: longSide,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), options as CFDictionary)
    }
}
