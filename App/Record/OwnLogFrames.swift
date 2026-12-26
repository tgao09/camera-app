import AVFoundation
import CamCore
import Foundation
import Metal
import VideoToolbox

/// Develops the sensor's own frames into Apple Log 2, for `OwnLogRecorder`.
/// `@unchecked Sendable`: the variables are set in `prepare`, before the first frame, and then only touched on the recorder's queue.
final class OwnLogFrames: TakeFrameMaking, @unchecked Sendable {
    /// 250 Mbit/s at full size, about 1.9 GB a minute, a quarter of ProRes RAW.
    static func hevcBitsPerSecond(for mode: VideoMode) -> Int { 250_000_000 * (mode.width * mode.height) / (4224 * 3024) }

    let input = FrameKind.bayer12
    private let calibrations: CalibrationStore
    /// What the test bench read from a RAW file, for values that live frames lack.
    private let known: BayerFrameValues
    private let usualPacking: BayerPacking?
    private var developer: BayerDeveloper?
    private var clip = LensCalibration.builtIn(.wide24).green
    private var packing: BayerPacking?

    init(calibrations: CalibrationStore, record: OwnLogRecord?) {
        self.calibrations = calibrations
        known = BayerFrameValues(described: record?.decoded ?? [:])
        if case .offered(let facts)? = record?.offer { usualPacking = facts.packing } else { usualPacking = nil }
    }

    func prepare(for plan: TakePlan) throws -> TakeFrameFormat {
        let developer = try BayerDeveloper()
        try developer.prepare(codec: plan.mode.codec)
        self.developer = developer
        let lens = plan.stop.lens
        // The green curve, as the zebras of this lens use it.
        clip = (calibrations.load().lenses.last { $0.calibration.lens == lens }?.calibration ?? .builtIn(lens)).green
        return TakeFrameFormat(width: plan.mode.width, height: plan.mode.height, videoSettings: Self.videoSettings(for: plan.mode))
    }

    func encode(_ frame: CameraFrame, into output: CVPixelBuffer, commands: any MTLCommandBuffer) throws {
        guard let developer else { throw BayerError.metal("not prepared") }
        // Settings and pool are made for the mode's size, and the developer would take half of it for the quick preview.
        let width = CVPixelBufferGetWidth(frame.pixelBuffer), height = CVPixelBufferGetHeight(frame.pixelBuffer)
        guard width == CVPixelBufferGetWidth(output), height == CVPixelBufferGetHeight(output) else {
            throw BayerError.badSize(width: width, height: height)
        }
        // A black or blown frame can't tell, so the next one is asked again.
        if packing == nil { packing = BayerPacking.detect(in: frame.pixelBuffer) }
        guard let parameters = BayerFrameValues(of: frame.pixelBuffer).filled(from: known)
            .parameters(packing: packing ?? usualPacking ?? .littleEndian, exposure: clip.linearClip(iso: frame.info.iso))
        else { throw RecordError.noColourValues }
        try developer.encode(commandBuffer: commands, raw: frame.pixelBuffer, parameters: parameters, into: output)
    }

    /// No color properties: with ordinary ones the encoder converts the picture. The tags come from the frames.
    static func videoSettings(for mode: VideoMode) -> [String: Any] {
        var settings: [String: Any] = [AVVideoCodecKey: mode.codec.avCodec.rawValue, AVVideoWidthKey: mode.width,
                                       AVVideoHeightKey: mode.height]
        if mode.codec == .hevc10 {
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoAverageBitRateKey: hevcBitsPerSecond(for: mode),
                AVVideoExpectedSourceFrameRateKey: mode.rate.timecodeBase,
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
            ] as [String: Any]
        }
        return settings
    }
}

/// What the test bench found out about our own Log, kept in the settings.
struct OwnLogRecord: Codable, Hashable, Sendable {
    /// An iOS update can change the frames, so the answer holds for one build.
    var iosBuild: String
    var offer: OwnLogOffer
    /// The attachments of a decoded RAW frame, as `BenchFrames` describes them.
    var decoded: [String: String]

    init(checks: [BenchCheckResult], iosBuild: String = DeviceInfo.iosBuild) {
        self.iosBuild = iosBuild
        offer = OwnLogOffer(checks)
        let prefix = "rawDual.decoded."
        decoded = [:]
        for (key, value) in checks.first(where: { $0.id == 9 })?.values ?? [:] where key.hasPrefix(prefix) {
            let name = String(key.dropFirst(prefix.count))
            if BayerFrameValues.keys.contains(name), let text = value.text { decoded[name] = text }
        }
    }
}

extension AppSettings {
    var ownLogOffer: OwnLogOffer {
        guard let ownLog, ownLog.iosBuild == DeviceInfo.iosBuild else { return .hidden(.notTested) }
        return ownLog.offer
    }
}

extension BayerFrameValues {
    static let keys = Set([
        kCVPixelBufferVersatileBayerKey_BayerPattern, kCVPixelBufferProResRAWKey_BlackLevel,
        kCVPixelBufferProResRAWKey_WhiteLevel, kCVPixelBufferProResRAWKey_ColorMatrix,
    ].map { $0 as String })

    /// Reads the texts of `BenchFrames` back. The gains are left out, because they belong to the white balance of
    /// that moment.
    init(described texts: [String: String]) {
        self.init()
        func text(_ key: CFString) -> String? { texts[key as String] }
        pattern = text(kCVPixelBufferVersatileBayerKey_BayerPattern).flatMap { Int($0) }.flatMap(BayerPattern.init(rawValue:))
        blackLevel = text(kCVPixelBufferProResRAWKey_BlackLevel).flatMap { Double($0) }
        whiteLevel = text(kCVPixelBufferProResRAWKey_WhiteLevel).flatMap { Double($0) }
        let numbers = (text(kCVPixelBufferProResRAWKey_ColorMatrix) ?? "").split(separator: " ").compactMap { Double($0) }
        if numbers.count == 9 { cameraToXYZ = Matrix3(numbers) }
    }
}
