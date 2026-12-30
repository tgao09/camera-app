@preconcurrency import AVFoundation
import CamCore
import CoreVideo
import Foundation

/// Questions about the real camera that no other part of the app asks. The fake camera doesn't answer them.
protocol BenchProbing: Actor {
    /// For the format of every mode: which mixes of manual values iOS says it accepts. The rest of each mix is on auto.
    func exposureMixes() -> [String: String]
    /// In photo mode: which RAW types the photo output lists, by how it is set up.
    func photoRAWTypes() async -> [String: String]
}

extension CaptureEngine: BenchProbing {
    func exposureMixes() -> [String: String] {
        let modes: [(String, CaptureMode)] = [
            ("log2", .video(FormatChoice.standardMode(.log2))), ("log2Hevc", .video(FormatChoice.standardMode(.log2, codec: .hevc10))),
            ("openGate", .video(FormatChoice.standardMode(.log2OpenGate))), ("raw", .video(FormatChoice.standardMode(.rawOpenGate))),
            ("photo", .photo(.proRAW48)),
        ]
        var answers: [String: String] = [:]
        for lens in Lens.allCases {
            guard let camera = FormatCatalog.device(for: lens) else { continue }
            let records = formatRecords(of: lens, camera: camera)
            for (name, mode) in modes {
                guard let index = FormatChoice.index(for: mode, in: records), camera.formats.indices.contains(index) else {
                    answers["mixes.\(lens.rawValue).\(name)"] = "no format"
                    continue
                }
                let format = camera.formats[index]
                answers["mixes.\(lens.rawValue).\(name).numbers"] = accepted(by: format, on: camera, staying: false)
                answers["mixes.\(lens.rawValue).\(name).current"] = accepted(by: format, on: camera, staying: true)
            }
        }
        return answers
    }

    /// `staying`: a manual value is asked for as "stay where you are" instead of as a number.
    private func accepted(by format: AVCaptureDevice.Format, on camera: AVCaptureDevice, staying: Bool) -> String {
        let hasRange = format.minLensAperture > 0 && format.maxLensAperture > format.minLensAperture
        let aperture = staying ? AVCaptureDevice.currentLensAperture
            : hasRange ? min(max(2.8, format.minLensAperture), format.maxLensAperture) : camera.lensAperture
        let duration = staying ? AVCaptureDevice.currentExposureDuration
            : CMTimeMaximum(format.minExposureDuration, CMTimeMinimum(CMTime(value: 1, timescale: 48), format.maxExposureDuration))
        let iso = staying ? AVCaptureDevice.currentISO : min(max(400, format.minISO), format.maxISO)
        let mixes: [(String, Bool, Bool, Bool)] = [
            ("iris", true, false, false), ("shutter", false, true, false), ("iso", false, false, true),
            ("iris+shutter", true, true, false), ("iris+iso", true, false, true), ("shutter+iso", false, true, true),
            ("all", true, true, true),
        ]
        let names = mixes.filter { _, hasIris, hasShutter, hasISO in
            (try? ObjC.catching("supportsExposureModeCustom") {
                format.supportsExposureModeCustom(lensAperture: hasIris ? aperture : AVCaptureDevice.autoLensAperture,
                                                  duration: hasShutter ? duration : AVCaptureDevice.autoExposureDuration,
                                                  iso: hasISO ? iso : AVCaptureDevice.autoISO)
            }) ?? false
        }.map(\.0)
        return names.isEmpty ? "none" : names.joined(separator: " ")
    }
}

/// Reads finished files the way an editor would.
enum BenchFileReader {
    /// Goes through every frame without decoding it.
    static func read(_ url: URL, rate: FrameRate) async throws -> TakeReadBack {
        guard FileManager.default.fileExists(atPath: url.path) else { throw BenchProblem("there is no file") }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw BenchProblem("no picture in the file") }
        let (descriptions, metadata) = try await (track.load(.formatDescriptions), asset.load(.metadata))
        guard let description = descriptions.first else { throw BenchProblem("the file doesn’t describe its picture") }
        let sound = try await asset.loadTracks(withMediaType: .audio).first
        let soundDescription = try await sound?.load(.formatDescriptions).first

        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw BenchProblem("the file can’t be read") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? BenchProblem("the file can’t be read") }
        var times: [Double] = []
        while let sample = output.copyNextSampleBuffer() {
            if sample.numSamples > 0, sample.presentationTimeStamp.isNumeric { times.append(sample.presentationTimeStamp.seconds) }
            // This runs on a thread that other tasks need too.
            if times.count % 24 == 0 { await Task.yield() }
        }
        if let error = reader.error { throw error }

        let size = CMVideoFormatDescriptionGetDimensions(description)
        let extensions = CMFormatDescriptionGetExtensions(description) as? [String: Any] ?? [:]
        func tag(_ key: CFString) -> String? { extensions[key as String] as? String }
        let log = tag(kCVImageBufferLogTransferFunctionKey).map {
            $0 == kCVImageBufferLogTransferFunction_AppleLog2 as String ? "AppleLog2" : $0
        }
        let matrix = tag(kCVImageBufferYCbCrMatrixKey).map {
            $0 == kCVImageBufferYCbCrMatrix_ITU_R_2020 as String ? "ITU_R_2020" : $0
        }
        let seconds = Double(times.count) / rate.value
        return TakeReadBack(codec: FormatCatalog.fourCharacters(CMFormatDescriptionGetMediaSubType(description)),
                            width: Int(size.width), height: Int(size.height), frames: times.count,
                            gaps: FrameGaps(times: times, rate: rate), logTransfer: log,
                            transfer: tag(kCVImageBufferTransferFunctionKey), matrix: matrix,
                            primaries: tag(kCVImageBufferColorPrimariesKey), audio: soundDescription.map(describe),
                            bytesPerSecond: seconds > 0 ? Double(TakeRules.fileBytes(url)) / seconds : 0,
                            metadata: metadata.compactMap { $0.identifier?.rawValue }.sorted())
    }

    private static func describe(_ sound: CMFormatDescription) -> String {
        let codec = FormatCatalog.fourCharacters(CMFormatDescriptionGetMediaSubType(sound))
        guard let basic = CMAudioFormatDescriptionGetStreamBasicDescription(sound)?.pointee else { return codec }
        return "\(codec) \(Int(basic.mSampleRate)) \(basic.mBitsPerChannel)"
    }

    /// Develops nothing: hands out the sensor values of the first frame of a RAW file and what is written beside them.
    static func firstRAWFrame(of url: URL) async throws -> (size: String, frame: BenchFrames.RAWFrame) {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw BenchProblem("no picture in the file") }
        var last: any Error = BenchProblem("iOS didn’t decode the RAW frame")
        for format in [kCVPixelFormatType_16VersatileBayer, BayerDeveloper.rawFormat] {
            do {
                let reader = try AVAssetReader(asset: asset)
                let output = try ObjC.catching("RAW track output") {
                    AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: format])
                }
                guard reader.canAdd(output) else { continue }
                try ObjC.catching("add RAW output") { reader.add(output) }
                guard try ObjC.catching("startReading", { reader.startReading() }) else { throw reader.error ?? last }
                defer { reader.cancelReading() }
                while let sample = output.copyNextSampleBuffer() {
                    guard let buffer = sample.imageBuffer else { continue }
                    let size = "\(CVPixelBufferGetWidth(buffer))x\(CVPixelBufferGetHeight(buffer)) "
                        + FormatCatalog.fourCharacters(CVPixelBufferGetPixelFormatType(buffer))
                    return (size, BenchFrames.RAWFrame(attachments: BenchFrames.attachments(of: buffer),
                                                       missing: BayerFrameValues(of: buffer).missing))
                }
                if let error = reader.error { last = error }
            } catch {
                last = error
            }
        }
        throw last
    }

    /// Why Pro Video Storage is busy, in iOS's own words.
    static func storageBusyReasons() -> String {
        guard let storage = AVProVideoStorage.shared else { return "not on this phone" }
        let reasons = storage.busyReasons.map(\.rawValue).sorted()
        return reasons.isEmpty ? "none" : reasons.joined(separator: " ")
    }
}
