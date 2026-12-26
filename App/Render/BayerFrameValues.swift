import CamCore
import CoreVideo
import Foundation

/// What a RAW frame says about itself. Apple promises these values only for decoded RAW files, so on a camera frame
/// each one may be missing. Fill gaps from a decoded file with `filled(from:)`, never with a guess.
struct BayerFrameValues: Sendable, Equatable {
    var pattern: BayerPattern?
    var blackLevel: Double?
    var whiteLevel: Double?
    var redFactor: Double?
    var blueFactor: Double?
    var cameraToXYZ: Matrix3?

    init() {}

    init(of buffer: CVPixelBuffer) {
        func value(_ key: CFString) -> Any? { CVBufferCopyAttachment(buffer, key, nil) }
        func number(_ key: CFString) -> Double? { (value(key) as? NSNumber)?.doubleValue }
        pattern = (value(kCVPixelBufferVersatileBayerKey_BayerPattern) as? NSNumber)
            .flatMap { BayerPattern(rawValue: $0.intValue) }
        blackLevel = number(kCVPixelBufferProResRAWKey_BlackLevel)
        whiteLevel = number(kCVPixelBufferProResRAWKey_WhiteLevel)
        redFactor = number(kCVPixelBufferProResRAWKey_WhiteBalanceRedFactor)
        blueFactor = number(kCVPixelBufferProResRAWKey_WhiteBalanceBlueFactor)
        if let data = value(kCVPixelBufferProResRAWKey_ColorMatrix) as? Data, data.count == 36 {
            cameraToXYZ = Matrix3(data.withUnsafeBytes { bytes in
                (0..<9).map { Double(bytes.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self)) }
            })
        }
    }

    /// Names of the values that are missing, for the report.
    var missing: [String] {
        [("pattern", pattern == nil), ("black level", blackLevel == nil), ("white level", whiteLevel == nil),
         ("red factor", redFactor == nil), ("blue factor", blueFactor == nil), ("color matrix", cameraToXYZ == nil)]
            .filter(\.1).map(\.0)
    }

    func filled(from other: BayerFrameValues) -> BayerFrameValues {
        var filled = self
        filled.pattern = pattern ?? other.pattern
        // The levels only make sense together, because a decoded file may use another scale.
        if blackLevel == nil || whiteLevel == nil {
            filled.blackLevel = other.blackLevel
            filled.whiteLevel = other.whiteLevel
        }
        filled.redFactor = redFactor ?? other.redFactor
        filled.blueFactor = blueFactor ?? other.blueFactor
        filled.cameraToXYZ = cameraToXYZ ?? other.cameraToXYZ
        return filled
    }

    /// `exposure` comes from `ClipCurve.linearClip(iso:)` of the lens's green curve. Nil while something is missing.
    func parameters(packing: BayerPacking, exposure: Double) -> BayerParameters? {
        guard let pattern, let blackLevel, let whiteLevel, let redFactor, let blueFactor, let cameraToXYZ else {
            return nil
        }
        return BayerParameters(pattern: pattern, packing: packing, blackLevel: blackLevel, whiteLevel: whiteLevel,
                               redFactor: redFactor, blueFactor: blueFactor, cameraToXYZ: cameraToXYZ,
                               exposure: exposure)
    }
}

extension BayerPacking {
    /// Looks at about a thousand groups spread over a `btp2` frame. The answer holds for
    /// the whole camera format. Nil when this frame can't tell, so ask the next one.
    static func detect(in buffer: CVPixelBuffer) -> BayerPacking? {
        guard CVPixelBufferGetPixelFormatType(buffer) == BayerDeveloper.rawFormat,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let columns = CVPixelBufferGetWidth(buffer) / 8, rows = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        var groups: [(UInt32, UInt32, UInt32)] = []
        for row in stride(from: 0, to: rows, by: max(1, rows / 32)) {
            for column in stride(from: 0, to: columns, by: max(1, columns / 32)) {
                let at = base + row * bytesPerRow + column * 12
                groups.append((at.loadUnaligned(as: UInt32.self), at.loadUnaligned(fromByteOffset: 4, as: UInt32.self),
                               at.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
            }
        }
        return detect(groups)
    }
}
