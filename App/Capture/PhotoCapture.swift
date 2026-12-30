@preconcurrency import AVFoundation
import CamCore
import Foundation

/// Photo mode: Apple's photo output beside a small live picture, following *Photos* in the camera rules.
/// The three photo modes share one format, so changing between them needs no new setup.
extension CaptureEngine {
    // MARK: Taking one

    /// The next photo may be asked for while this one is still being processed, as soon as `photoReadiness` allows it.
    func capturePhoto(_ mode: PhotoMode, turn: ScreenTurn?) async throws -> CapturedPhoto {
        let processor = try await startPhoto(mode, turn: turn)
        return try await processor.photo()
    }

    /// Holds the exclusive turn only until iOS has taken the request.
    private func startPhoto(_ mode: PhotoMode, turn: ScreenTurn?) async throws -> PhotoProcessor {
        await beginExclusive()
        defer { endExclusive() }
        try checkIsReady(for: mode)
        try await waitForOutputAndExposure()
        try checkIsReady(for: mode)     // a call may have come in between
        guard let photoOutput, let device else { throw CameraError.notRunning }
        guard mode != .bayer12 || device.videoZoomFactor == 1 else { throw CameraError.photoNeedsFullPicture }
        guard let settings = photoSettings(for: mode, format: device.activeFormat) else {
            throw CameraError.photoNotOffered(mode, nearest: FormatChoice.nearest(to: mode, in: offeredPhotoModes(device.activeFormat)))
        }
        // Turns no pixels. It only writes the angle into the file.
        let angle = CGFloat(fileDegrees(turn))
        if let connection = photoOutput.connection(with: .video), connection.isVideoRotationAngleSupported(angle) {
            try ObjC.catching("videoRotationAngle") { connection.videoRotationAngle = angle }
        }

        let now = state.value, id = settings.uniqueID
        let shot = PhotoProcessor.Shot(mode: mode, stop: now.stop, requested: now.exposure, readout: now.readout,
                                       whiteBalance: now.whiteBalance, takenAt: .now)
        let processor = PhotoProcessor(shot) { [weak self] in
            Task { [weak self] in await self?.photoEnded(id) }
        }
        shots[id] = processor
        do {
            try ObjC.catching("capturePhoto") { photoOutput.capturePhoto(with: settings, delegate: processor) }
        } catch {
            shots[id] = nil
            throw error
        }
        publishPhotoReadiness()
        // iOS promises a last call for every photo. If it never comes, the caller still gets an answer.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            await self?.photoTimedOut(id)
        }
        return processor
    }

    private func checkIsReady(for mode: PhotoMode) throws {
        let now = state.value
        guard now.phase == .running, isConfigured, session.isRunning, !session.isInterrupted else { throw CameraError.notRunning }
        // The mode may have changed while this waited for its turn.
        guard now.mode == .photo(mode) else { throw CameraError.modeChanged }
    }

    /// iOS would also take a request that it can't serve yet, and then deliver the photo at some later moment.
    /// And a dial that was moved just before the shutter should count.
    private func waitForOutputAndExposure() async throws {
        let start = ContinuousClock.now
        // The frame that is still exposing with the old shutter has to end first.
        let shutter = max(state.value.readout?.shutterSeconds ?? 0, wantedExposure.shutterSeconds.manualValue ?? 0)
        let exposurePatience = Duration.seconds(0.5 + 2 * shutter)
        while true {
            let isOutputReady = photoOutput?.captureReadiness == .ready
            let waited = start.duration(to: .now)
            if isOutputReady, exposureGate.isIdle || waited > exposurePatience { return }
            if !isOutputReady, waited > .seconds(2) { throw CameraError.photoBusy }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func photoEnded(_ id: Int64) {
        shots[id] = nil
        publishPhotoReadiness()
    }

    private func photoTimedOut(_ id: Int64) {
        shots[id]?.giveUp(CameraError.photoLost)
    }

    /// Before the session changes or stops. Every caller gets its photo, or an error after `patience`.
    func finishPhotos(within patience: Duration) async {
        let deadline = ContinuousClock.now + patience
        while !shots.isEmpty, ContinuousClock.now < deadline {
            // Detached, so that a cancelled caller waits too instead of losing the photos.
            await Task.detached { try? await Task.sleep(for: .milliseconds(20)) }.value
        }
        for shot in shots.values { shot.giveUp(CameraError.photoLost) }
        shots = [:]
    }

    // MARK: Setting up

    /// Together with the format, which decides about the sizes. All of this is slow once the session runs.
    /// Plain RAW gets a setup of its own: beside ProRAW, 48 MP and responsive capture, iOS listed no Bayer type on tony's phone.
    func setUpPhotoOutput(for format: AVCaptureDevice.Format, mode: CaptureMode) throws {
        let isPlainRAW = mode == .photo(.bayer12)
        try setUpPhotoOutput(for: format, proRAW: !isPlainRAW, responsive: !isPlainRAW, large: !isPlainRAW)
    }

    private func setUpPhotoOutput(for format: AVCaptureDevice.Format, proRAW: Bool, responsive: Bool, large: Bool) throws {
        guard let photoOutput else { return }
        let sizes = format.supportedMaxPhotoDimensions
        let size = large ? sizes.max { $0.pixels < $1.pixels }
            : FormatChoice.photoSizeIndex(for: .bayer12, in: sizes.map(\.pixels)).map { sizes[$0] }
        if let largest = size,
           largest.pixels != photoOutput.maxPhotoDimensions.pixels {
            try ObjC.catching("maxPhotoDimensions") { photoOutput.maxPhotoDimensions = largest }
        }
        if photoOutput.maxPhotoQualityPrioritization != .balanced {
            try ObjC.catching("maxPhotoQualityPrioritization") { photoOutput.maxPhotoQualityPrioritization = .balanced }
        }
        if photoOutput.isAppleProRAWSupported, photoOutput.isAppleProRAWEnabled != proRAW {
            try ObjC.catching("isAppleProRAWEnabled") { photoOutput.isAppleProRAWEnabled = proRAW }
        }
        // Lets the next photo start while the last one is still being processed.
        if photoOutput.isResponsiveCaptureSupported, photoOutput.isResponsiveCaptureEnabled != responsive {
            try ObjC.catching("isResponsiveCaptureEnabled") { photoOutput.isResponsiveCaptureEnabled = responsive }
        }
    }

    /// Finds out what this lens really offers, which only a connected output knows. What it doesn't offer is hidden.
    func checkPhotoModes(wanted: PhotoMode, lens: Lens, format: AVCaptureDevice.Format) throws {
        var offered = offeredPhotoModes(format)
        if !offered.contains(wanted) {
            // Like the codecs of video, the lists sometimes need one more empty configuration.
            try inConfiguration { try setUpPhotoOutput(for: format, mode: .photo(wanted)) }
            offered = offeredPhotoModes(format)
        }
        Log.info(.camera, "photo output", [
            "lens": lens.rawValue, "offered": offered.map(\.rawValue).joined(separator: " "),
            "raw": rawPhotoTypes,
            "sizes": format.supportedMaxPhotoDimensions.map { "\($0.width)x\($0.height)" }.joined(separator: " "),
            "responsive": photoOutput?.isResponsiveCaptureEnabled ?? false,
        ])
        // Nothing at all says more about this setup than about the lens.
        guard !offered.isEmpty else { throw CameraError.layout("the photo output offers no mode") }
        // A setup only tells about its own modes. The others stay as they were until they are tried.
        let judged = PhotoMode.allCases.filter { ($0 == .bayer12) == (wanted == .bayer12) }
        missingPhotoModes[lens, default: []].subtract(judged)
        missingPhotoModes[lens, default: []].formUnion(Set(judged).subtracting(offered))
        guard offered.contains(wanted) else {
            // Plain RAW's own setup has ProRAW switched off, so it can't say that ProRAW works.
            if wanted == .bayer12, missingPhotoModes[lens]?.contains(.proRAW48) != true { offered.append(.proRAW48) }
            throw CameraError.photoNotOffered(wanted, nearest: FormatChoice.nearest(to: wanted, in: offered))
        }
    }

    private var rawPhotoTypes: String {
        (photoOutput?.availableRawPhotoPixelFormatTypes ?? []).map(FormatCatalog.fourCharacters).joined(separator: " ")
    }

    /// For the test bench: the RAW types the photo output lists in each setup, also with formats that have no 48 MP.
    /// The session needs a new mode afterwards.
    func photoRAWTypes() async -> [String: String] {
        await beginExclusive()
        defer { endExclusive() }
        await finishPhotos(within: .seconds(10))
        guard photoOutput != nil, isConfigured, let device else { return [:] }
        isConfigured = false
        acceptsControls = false
        var answers: [String: String] = [:]
        func ask(_ name: String, _ change: () throws -> Void) {
            do {
                try inConfiguration(change)
                answers[name] = rawPhotoTypes.isEmpty ? "none" : rawPhotoTypes
            } catch { answers[name] = "\(error)" }
        }
        let format = device.activeFormat
        for proRAW in [true, false] {
            for responsive in [true, false] {
                for large in [true, false] {
                    ask("proRAW \(proRAW), responsive \(responsive), \(large ? "48" : "12") MP") {
                        try setUpPhotoOutput(for: format, proRAW: proRAW, responsive: responsive, large: large)
                    }
                }
            }
        }
        do { try leaveCustomExposure(of: device) } catch {      // a new format under a set exposure can crash
            answers["formats"] = "\(error)"
            return answers
        }
        let small = 4032 * 3024
        for other in device.formats where other.supportedMaxPhotoDimensions.map(\.pixels).max() == small {
            let size = CMVideoFormatDescriptionGetDimensions(other.formatDescription)
            let pixels = FormatCatalog.fourCharacters(CMFormatDescriptionGetMediaSubType(other.formatDescription))
            guard pixels == "420f", size.width * 3 == size.height * 4, size.width >= 1920 else { continue }
            ask("format \(size.width)x\(size.height)") {
                try locked(device) { try ObjC.catching("activeFormat") { device.activeFormat = other } }
                try setUpPhotoOutput(for: other, proRAW: false, responsive: false, large: false)
            }
        }
        // The next mode starts it again.
        if session.isRunning { session.stopRunning() }
        for (setup, types) in freshRAWTypes() { answers[setup] = types }
        return answers
    }

    /// The same question to sessions that never run and have nothing else in them, with every lens. They show whether
    /// something in our own session is in the way, such as the small live picture or the format chosen by hand.
    private func freshRAWTypes() -> [String: String] {
        var answers: [String: String] = [:]
        for lens in Lens.allCases {
            guard let camera = FormatCatalog.device(for: lens) else { continue }
            for proRAW in [false, true] {
                for hasFrames in [false, true] {
                    let name = "fresh \(lens.rawValue), photo preset, proRAW \(proRAW)" + (hasFrames ? ", with frames" : "")
                    do {
                        try leaveCustomExposure(of: camera)     // the preset changes the format
                        let session = AVCaptureSession(), output = AVCapturePhotoOutput()
                        let input = try AVCaptureDeviceInput(device: camera)
                        guard session.canAddInput(input), session.canSetSessionPreset(.photo) else {
                            throw CameraError.layout("input or preset refused")
                        }
                        try ObjC.catching("sessionPreset") {
                            session.sessionPreset = .photo
                            session.addInput(input)
                        }
                        for output: AVCaptureOutput in hasFrames ? [output, AVCaptureVideoDataOutput()] : [output] {
                            guard session.canAddOutput(output) else { throw CameraError.layout("output refused") }
                            try ObjC.catching("addOutput") { session.addOutput(output) }
                        }
                        if output.isAppleProRAWSupported {
                            try ObjC.catching("isAppleProRAWEnabled") { output.isAppleProRAWEnabled = proRAW }
                        }
                        let types = output.availableRawPhotoPixelFormatTypes.map(FormatCatalog.fourCharacters)
                        answers[name] = types.isEmpty ? "none" : types.joined(separator: " ")
                    } catch { answers[name] = "\(error)" }
                }
            }
        }
        return answers
    }

    /// From one photo mode to another on the same lens. False when that needs a new setup.
    func switchPhotoMode(to mode: CaptureMode, stop: FocalStop, layout: CaptureLayout?) async throws -> Bool {
        // Plain RAW must not see a zoom while it is being taken, and the other modes allow one.
        if state.value.mode == .photo(.bayer12) { await finishPhotos(within: .seconds(10)) }
        let now = state.value
        guard case .photo(let photo) = mode, case .photo(let old) = now.mode, (photo == .bayer12) == (old == .bayer12), layout == nil || layout == .photo, now.layout == .photo,
              isConfigured, session.isRunning, acceptsControls, stop.lens == now.stop.lens, let device,
              let index = FormatChoice.index(for: mode, in: formatRecords(of: stop.lens, camera: device)),
              device.formats.indices.contains(index), device.formats[index] == device.activeFormat else { return false }
        let offered = offeredPhotoModes(device.activeFormat)
        guard offered.contains(photo) else {
            throw CameraError.photoNotOffered(photo, nearest: FormatChoice.nearest(to: photo, in: offered))
        }
        if stop != now.stop { try setZoom(stop, on: device) }
        state.update {
            $0.mode = mode
            $0.stop = stop
        }
        return true
    }

    private func offeredPhotoModes(_ format: AVCaptureDevice.Format) -> [PhotoMode] {
        PhotoMode.allCases.filter { photoSettings(for: $0, format: format) != nil }
    }

    /// New settings for one photo, because iOS takes each object only once. nil = not offered.
    private func photoSettings(for mode: PhotoMode, format: AVCaptureDevice.Format) -> AVCapturePhotoSettings? {
        let sizes = format.supportedMaxPhotoDimensions
        guard let photoOutput, let index = FormatChoice.photoSizeIndex(for: mode, in: sizes.map(\.pixels)) else { return nil }
        let settings: AVCapturePhotoSettings
        switch mode {
        case .bayer12, .proRAW48:
            let fits = mode == .bayer12 ? AVCapturePhotoOutput.isBayerRAWPixelFormat : AVCapturePhotoOutput.isAppleProRAWPixelFormat
            guard let type = photoOutput.availableRawPhotoPixelFormatTypes.first(where: { fits($0) }) else { return nil }
            settings = AVCapturePhotoSettings(rawPixelFormatType: type)
            // A small picture inside the DNG, so that a thumbnail needs no developing. Windows shows it too.
            if let codec = settings.availableRawEmbeddedThumbnailPhotoCodecTypes.first {
                // The photo is worth more than its thumbnail, so a refusal is only logged.
                _ = try? ObjC.catching("rawEmbeddedThumbnailPhotoFormat") {
                    settings.rawEmbeddedThumbnailPhotoFormat = [AVVideoCodecKey: codec, AVVideoWidthKey: 1024, AVVideoHeightKey: 768]
                }
            }
        case .heif48:
            guard photoOutput.availablePhotoCodecTypes.contains(.hevc) else { return nil }
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
        }
        guard (try? ObjC.catching("settings.maxPhotoDimensions") { settings.maxPhotoDimensions = sizes[index] }) != nil else { return nil }
        // Plain RAW allows nothing else, and only `.speed` keeps an exposure set by hand for sure.
        settings.photoQualityPrioritization = mode == .bayer12 ? .speed : .balanced
        return settings
    }

    // MARK: Readiness

    /// Called for every new setup, also for one without a photo output.
    func observePhotoOutput() {
        photoObserver?.invalidate()
        photoObserver = photoOutput?.observe(\.captureReadiness) { @Sendable [weak self] _, _ in
            guard let self else { return }
            // Reads the value again there, so two changes in a row can't end in the wrong order.
            self.queue.async { self.assumeIsolated { $0.publishPhotoReadiness() } }
        }
        publishPhotoReadiness()
    }

    func publishPhotoReadiness() {
        let new = photoOutput.map { PhotoReadiness($0.captureReadiness) } ?? .off
        guard new != state.value.photoReadiness else { return }
        state.update { $0.photoReadiness = new }
    }
}

private extension PhotoReadiness {
    init(_ readiness: AVCapturePhotoOutput.CaptureReadiness) {
        self = switch readiness {
        case .sessionNotRunning: .off
        case .ready: .ready
        case .notReadyMomentarily: .pausing
        case .notReadyWaitingForCapture, .notReadyWaitingForProcessing: .busy
        @unknown default: .busy
        }
    }
}

private extension CMVideoDimensions {
    var pixels: Int { Int(width) * Int(height) }
}
