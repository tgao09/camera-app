import CamCore
import CoreMedia
import CoreVideo
import Foundation
import ImageIO

extension FrameColour {
    /// Reads the tags iOS put on a frame. A tag that is missing takes its value from `missing`.
    init(tagsOf buffer: CVPixelBuffer, missing: FrameColour) {
        func tag(_ key: CFString) -> String? { CVBufferCopyAttachment(buffer, key, nil) as? String }
        let pixelFormat = CVPixelBufferGetPixelFormatType(buffer)
        self.init(log: tag(kCVImageBufferLogTransferFunctionKey), transfer: tag(kCVImageBufferTransferFunctionKey),
                  primaries: tag(kCVImageBufferColorPrimariesKey), matrix: tag(kCVImageBufferYCbCrMatrixKey),
                  isFullRange: Self.fullRange.contains(pixelFormat), bitDepth: Self.eightBit.contains(pixelFormat) ? 8 : 10,
                  missing: missing)
    }

    init(log: String?, transfer: String?, primaries: String?, matrix: String?, isFullRange: Bool, bitDepth: Int,
         missing: FrameColour) {
        self = missing
        self.isFullRange = isFullRange
        self.bitDepth = bitDepth
        if let transfer, let known = Self.transfers[transfer] { self.transfer = known }
        if let primaries, let known = Self.knownPrimaries[primaries] { self.primaries = known }
        if let matrix, let known = Self.matrices[matrix] { self.matrix = known }
        // Log frames name their curve in a tag of its own, which wins over the ordinary ones.
        if let log, let known = Self.logPrimaries[log] {
            self.transfer = .appleLog
            self.primaries = known
            if matrix == nil { self.matrix = .bt2020 }
        }
    }

    private static let transfers: [String: Transfer] = [
        kCVImageBufferTransferFunction_ITU_R_2100_HLG as String: .hlg,
        kCVImageBufferTransferFunction_sRGB as String: .sRGB,
        kCVImageBufferTransferFunction_ITU_R_709_2 as String: .rec709,
        kCVImageBufferTransferFunction_ITU_R_2020 as String: .rec709,   // the same curve
    ]
    private static let knownPrimaries: [String: Primaries] = [
        kCVImageBufferColorPrimaries_ITU_R_2020 as String: .rec2020,
        kCVImageBufferColorPrimaries_P3_D65 as String: .displayP3,
        kCVImageBufferColorPrimaries_ITU_R_709_2 as String: .rec709,
    ]
    private static let matrices: [String: Matrix] = [
        kCVImageBufferYCbCrMatrix_ITU_R_2020 as String: .bt2020,
        kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String: .bt709,
        kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String: .bt601,
    ]
    private static let logPrimaries: [String: Primaries] = [
        kCVImageBufferLogTransferFunction_AppleLog2 as String: .appleWideGamut,
        kCVImageBufferLogTransferFunction_AppleLog as String: .rec2020,
    ]

    static func hasTags(_ buffer: CVPixelBuffer) -> Bool {
        [kCVImageBufferLogTransferFunctionKey, kCVImageBufferTransferFunctionKey, kCVImageBufferColorPrimariesKey]
            .contains { CVBufferCopyAttachment(buffer, $0, nil) != nil }
    }

    /// Whether the frame says how light became numbers.
    static func hasCurve(_ buffer: CVPixelBuffer) -> Bool {
        [kCVImageBufferLogTransferFunctionKey, kCVImageBufferTransferFunctionKey]
            .contains { CVBufferCopyAttachment(buffer, $0, nil) != nil }
    }

    private static let fullRange: Set<OSType> = [
        kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_422YpCbCr8BiPlanarFullRange,
        kCVPixelFormatType_420YpCbCr10BiPlanarFullRange, kCVPixelFormatType_422YpCbCr10BiPlanarFullRange,
    ]
    private static let eightBit: Set<OSType> = [
        kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_422YpCbCr8BiPlanarFullRange,
        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange,
    ]
}

/// The exposure a frame was taken with, from its own Exif data.
struct FrameExposure: Equatable {
    var iso: Double
    var shutterSeconds: Double
    var aperture: Double?

    /// nil when the frame doesn't say, and then the device's values stand in.
    init?(exif: [String: Any]?) {
        guard let exif,
              let shutter = (exif[kCGImagePropertyExifExposureTime as String] as? NSNumber)?.doubleValue, shutter > 0,
              let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.doubleValue, iso > 0
        else { return nil }
        self.iso = iso
        shutterSeconds = shutter
        aperture = (exif[kCGImagePropertyExifFNumber as String] as? NSNumber).map(\.doubleValue).flatMap { $0 > 0 ? $0 : nil }
    }

    init?(of sampleBuffer: CMSampleBuffer) {
        self.init(exif: CMGetAttachment(sampleBuffer, key: kCGImagePropertyExifDictionary, attachmentModeOut: nil)
            as? [String: Any])
    }
}
