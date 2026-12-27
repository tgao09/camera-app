import CamCore
import CoreImage
import Foundation
import Metal

/// One photo to render. The sidecar says with which look and which grain.
struct DevelopJob: Sendable {
    let raw: URL
    let sidecar: PhotoSidecar
}

/// Everything about a photo that needs iOS and the GPU, so that the line of photos can be tested without them.
/// The finisher calls it from one queue, never from two at a time.
protocol PhotoDeveloping: AnyObject, Sendable {
    /// An upright picture, at most `longSide` pixels long.
    func preview(_ job: DevelopJob, longSide: Int, stop: DevelopStop) throws -> CGImage
    /// Writes the finished picture to `url`.
    func write(_ job: DevelopJob, isHalfSize: Bool, as format: FinishedPhotoFormat, to url: URL, stop: DevelopStop) throws
    /// Gives back what is only useful for the next photo.
    func rest()
}

/// RAW file in, finished film photo out. The RAW file is only read.
/// `@unchecked Sendable`: used from the finisher's queue only.
final class PhotoDeveloper: PhotoDeveloping, @unchecked Sendable {
    private let renderer: DevelopRenderer
    private lazy var context = DevelopRAW.makeContext()

    init(files: LUTFiles) {
        // Its own renderers, so that a photo never changes what the preview or a finished copy has prepared.
        renderer = DevelopRenderer(cube: CubeRenderer(files: files), film: FilmEngine.makeRenderer(.finish))
    }

    func preview(_ job: DevelopJob, longSide: Int, stop: DevelopStop) throws -> CGImage {
        try autoreleasepool {
            let raw = try open(job)
            let side = max(raw.nativeSize.width, raw.nativeSize.height)
            guard side > 0 else { throw DevelopError.unreadable }
            let orientation = raw.orientation
            let picture = try picture(raw, scale: min(1, Double(longSide) / side), job, stop)
            return try DevelopFile.image(picture, orientation: orientation, framing: job.sidecar.framing, context: context)
        }
    }

    func write(_ job: DevelopJob, isHalfSize: Bool, as format: FinishedPhotoFormat, to url: URL, stop: DevelopStop) throws {
        try autoreleasepool {
            let raw = try open(job)
            Log.info(.photo, "RAW opened", ["file": job.raw.lastPathComponent, "decoder": DevelopRAW.facts(raw)])
            let orientation = raw.orientation       // the file's own, before it is set to straight
            // The linear photo is gone when this returns, before the file is written.
            let picture = try picture(raw, scale: isHalfSize ? 0.5 : 1, job, stop)
            try stop.check()
            let properties = DevelopFile.properties(from: DevelopFile.properties(of: job.raw), sidecar: job.sidecar)
            try DevelopFile.write(picture, orientation: orientation, framing: job.sidecar.framing, properties: properties, as: format, to: url, context: context)
        }
    }

    func rest() { context.clearCaches() }

    private func open(_ job: DevelopJob) throws -> CIRAWFilter {
        try DevelopRAW.open(job.raw, mode: job.sidecar.mode, whiteBalance: job.sidecar.whiteBalance)
    }

    private func picture(_ raw: CIRAWFilter, scale: Double, _ job: DevelopJob, _ stop: DevelopStop) throws -> CVPixelBuffer {
        try stop.check()
        let photo = try autoreleasepool { try DevelopRAW.texture(raw, scale: scale, context: context) }
        return try renderer.picture(from: photo, look: job.sidecar.look, seed: job.sidecar.seed,
                                    focalLength35: Double(job.sidecar.stop.rawValue), stop: stop)
    }
}
