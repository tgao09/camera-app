import AVFoundation
import CamCore

/// Describes the phone's rear cameras in plain values, for choosing a format and for the report.
enum FormatCatalog {
    /// The physical camera behind a lens button. Never the combined one, which swaps lenses by itself.
    static func device(for lens: Lens) -> AVCaptureDevice? {
        let type: AVCaptureDevice.DeviceType = switch lens {
        case .ultraWide13: .builtInUltraWideCamera
        case .wide24: .builtInWideAngleCamera
        case .tele100: .builtInTelephotoCamera
        }
        return AVCaptureDevice.default(type, for: .video, position: .back)
    }

    /// In the order of `device.formats`, so an index into one is an index into the other.
    static func records(of device: AVCaptureDevice, lens: Lens) -> [FormatRecord] {
        device.formats.map { record(of: $0, lens: lens) }
    }

    static func capabilities(of lens: Lens, device: AVCaptureDevice, format: AVCaptureDevice.Format,
                             records: [FormatRecord], isHidden: (VideoMode) -> Bool) -> LensCapabilities {
        func range(_ low: Float, _ high: Float) -> ClosedRange<Double> { Double(low)...Double(max(low, high)) }
        let shortest = format.minExposureDuration.seconds, longest = format.maxExposureDuration.seconds
        let iris = format.minLensAperture > 0 ? range(format.minLensAperture, format.maxLensAperture)
            : range(device.lensAperture, device.lensAperture)
        let stops = format.recommendedLensApertureStops.map(Double.init)
        return LensCapabilities(
            lens: lens,
            apertureStops: stops.isEmpty ? [iris.lowerBound] : stops,
            apertureRange: iris,
            isoRange: range(format.minISO, format.maxISO),
            shutterRange: shortest...max(shortest, longest),
            maxZoomBeforeUpscale: Double(format.videoZoomFactorUpscaleThreshold),
            supportsManualFocus: device.isLockingFocusWithCustomLensPositionSupported,
            videoModes: FormatChoice.videoModes(in: records).filter { !isHidden($0) },
            photoModes: FormatChoice.photoModes(in: records),
            driveModes: FormatChoice.driveModes(in: records).filter { !isHidden($0) })
    }

    private static func record(of format: AVCaptureDevice.Format, lens: Lens) -> FormatRecord {
        let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let ranges = format.videoSupportedFrameRateRanges
        return FormatRecord(
            lens: lens, width: Int(size.width), height: Int(size.height),
            pixelFormat: fourCharacters(CMFormatDescriptionGetMediaSubType(format.formatDescription)),
            minFPS: ranges.map(\.minFrameRate).min() ?? 0, maxFPS: ranges.map(\.maxFrameRate).max() ?? 0,
            colorSpaces: format.supportedColorSpaces.map(name),
            isoMin: Double(format.minISO), isoMax: Double(format.maxISO),
            apertureMin: short(format.minLensAperture), apertureMax: short(format.maxLensAperture),
            apertureStops: format.recommendedLensApertureStops.map(short),
            shutterMin: format.minExposureDuration.seconds, shutterMax: format.maxExposureDuration.seconds,
            binned: format.isVideoBinned,
            photoSizes: format.supportedMaxPhotoDimensions.map { "\($0.width)x\($0.height)" },
            zoomBeforeUpscale: Double(format.videoZoomFactorUpscaleThreshold),
            stabilization: stabilizationModes.filter { format.isVideoStabilizationModeSupported($0.mode) }.map(\.name))
    }

    /// 1.48 as a Float turns into 1.4800000190734863, which nobody wants to read in a report.
    private static func short(_ value: Float) -> Double { (Double(value) * 10_000).rounded() / 10_000 }

    static func fourCharacters(_ code: OSType) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> OSType($0)) }
        return bytes.allSatisfy { (32..<127).contains($0) } ? String(decoding: bytes, as: UTF8.self) : String(code)
    }

    private static func name(_ space: AVCaptureColorSpace) -> String {
        switch space {
        case .sRGB: "sRGB"
        case .P3_D65: "P3_D65"
        case .HLG_BT2020: "HLG_BT2020"
        case .appleLog: "appleLog"
        case .appleLog2: "appleLog2"
        @unknown default: "unknown \(space.rawValue)"
        }
    }

    static func stabilizationMode(named name: String) -> AVCaptureVideoStabilizationMode? {
        stabilizationModes.first { $0.name == name }?.mode
    }

    static func name(of mode: AVCaptureVideoStabilizationMode) -> String {
        stabilizationModes.first { $0.mode == mode }?.name ?? "unknown \(mode.rawValue)"
    }

    private static let stabilizationModes: [(mode: AVCaptureVideoStabilizationMode, name: String)] = [
        (.off, "off"), (.standard, "standard"), (.cinematic, "cinematic"),
        (.cinematicExtended, "cinematicExtended"), (.previewOptimized, "previewOptimized"),
        (.cinematicExtendedEnhanced, "cinematicExtendedEnhanced"),
    ]
}
