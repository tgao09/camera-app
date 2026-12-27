import CamCore
import CoreImage
import CoreVideo
import Foundation
import ImageIO

/// Writes the finished picture, with the facts of the photo it was made from.
enum DevelopFile {
    static let quality = 0.92

    /// The picture is turned upright here, so every program shows it the right way up.
    static func write(_ picture: CVPixelBuffer, orientation: CGImagePropertyOrientation, framing: FramingGuide? = nil, properties: [String: Any],
                      as format: FinishedPhotoFormat, to url: URL, context: CIContext) throws {
        guard let space = CGColorSpace(name: CGColorSpace.displayP3) else { throw DevelopError.notWritten("no Display P3") }
        let image = upright(picture, orientation, framing, space).settingProperties(properties)
        let options = [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality]
        do {
            switch format {
            case .heic: try context.writeHEIF10Representation(of: image, to: url, colorSpace: space, options: options)
            case .jpeg: try context.writeJPEGRepresentation(of: image, to: url, colorSpace: space, options: options)
            }
        } catch {
            throw DevelopError.notWritten(error.localizedDescription)
        }
    }

    /// For the screen.
    static func image(_ picture: CVPixelBuffer, orientation: CGImagePropertyOrientation, framing: FramingGuide? = nil,
                      context: CIContext) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.displayP3) else { throw DevelopError.noMemory }
        let image = upright(picture, orientation, framing, space)
        guard let made = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: space) else {
            throw DevelopError.noMemory
        }
        return made
    }

    /// Cropped before it is turned, because the guides on the screen lie along the long side of the sensor.
    private static func upright(_ picture: CVPixelBuffer, _ orientation: CGImagePropertyOrientation, _ framing: FramingGuide?,
                                _ space: CGColorSpace) -> CIImage {
        let whole = CIImage(cvPixelBuffer: picture, options: [.colorSpace: space])
        guard let framing, framing != .none else { return whole.oriented(orientation) }
        let crop = framing.rect(width: CVPixelBufferGetWidth(picture), height: CVPixelBufferGetHeight(picture))
        // It lies in the middle, so it doesn't matter that Core Image counts rows from the bottom. The file wants to begin at 0.
        return whole.cropped(to: CGRect(x: crop.x, y: crop.y, width: crop.width, height: crop.height))
            .transformed(by: CGAffineTransform(translationX: -CGFloat(crop.x), y: -CGFloat(crop.y)))
            .oriented(orientation)
    }

    /// What the RAW file says about itself, as ImageIO reads it.
    static func properties(of url: URL) -> [String: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return [:] }
        return all
    }

    /// Only the facts on these lists go into the finished file. A place isn't one of them.
    private static var exifKeys: [CFString] { [
        kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifDateTimeDigitized,
        kCGImagePropertyExifOffsetTime, kCGImagePropertyExifOffsetTimeOriginal, kCGImagePropertyExifOffsetTimeDigitized,
        kCGImagePropertyExifSubsecTimeOriginal, kCGImagePropertyExifSubsecTimeDigitized,
        kCGImagePropertyExifExposureTime, kCGImagePropertyExifFNumber, kCGImagePropertyExifISOSpeedRatings,
        kCGImagePropertyExifShutterSpeedValue, kCGImagePropertyExifApertureValue, kCGImagePropertyExifBrightnessValue,
        kCGImagePropertyExifExposureBiasValue, kCGImagePropertyExifExposureProgram, kCGImagePropertyExifExposureMode,
        kCGImagePropertyExifMeteringMode, kCGImagePropertyExifWhiteBalance, kCGImagePropertyExifFlash,
        kCGImagePropertyExifFocalLength, kCGImagePropertyExifFocalLenIn35mmFilm,
        kCGImagePropertyExifLensMake, kCGImagePropertyExifLensModel, kCGImagePropertyExifLensSpecification,
    ] }
    private static var tiffKeys: [CFString] { [
        kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFDateTime,
    ] }

    /// `raw` is what `properties(of:)` returned. What it lacks comes from the sidecar.
    static func properties(from raw: [String: Any], sidecar: PhotoSidecar) -> [String: Any] {
        func pick(_ keys: [CFString], from name: CFString) -> [String: Any] {
            let part = raw[name as String] as? [String: Any] ?? [:]
            return part.filter { entry in keys.contains { $0 as String == entry.key } }
        }
        func fill(_ part: inout [String: Any], _ key: CFString, _ value: Any?) {
            if part[key as String] == nil { part[key as String] = value }
        }
        let frame = sidecar.frame
        let taken = exifDate(sidecar.takenAt)
        var exif = pick(exifKeys, from: kCGImagePropertyExifDictionary)
        fill(&exif, kCGImagePropertyExifDateTimeOriginal, taken)
        fill(&exif, kCGImagePropertyExifExposureTime, frame.shutterSeconds > 0 ? frame.shutterSeconds : nil)
        fill(&exif, kCGImagePropertyExifFNumber, frame.aperture > 0 ? frame.aperture : nil)
        fill(&exif, kCGImagePropertyExifISOSpeedRatings, frame.iso > 0 ? [Int(frame.iso.rounded())] : nil)
        fill(&exif, kCGImagePropertyExifFocalLenIn35mmFilm, sidecar.stop.rawValue)
        var tiff = pick(tiffKeys, from: kCGImagePropertyTIFFDictionary)
        fill(&tiff, kCGImagePropertyTIFFDateTime, taken)
        tiff[kCGImagePropertyTIFFImageDescription as String] = sidecar.look?.name ?? "Normal view"
        tiff[kCGImagePropertyTIFFSoftware as String] = "ProCam \(AppInfo.version)"
        // The pixels are upright already.
        tiff[kCGImagePropertyTIFFOrientation as String] = 1
        return [kCGImagePropertyExifDictionary as String: exif, kCGImagePropertyTIFFDictionary as String: tiff,
                kCGImagePropertyOrientation as String: 1]
    }

    /// "2026:12:26 15:30:00", in the phone's time zone like the camera writes it.
    static func exifDate(_ date: Date, in zone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let part = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d:%02d:%02d %02d:%02d:%02d", part.year ?? 0, part.month ?? 0, part.day ?? 0,
                      part.hour ?? 0, part.minute ?? 0, part.second ?? 0)
    }
}
