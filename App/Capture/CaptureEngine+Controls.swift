@preconcurrency import AVFoundation
import CamCore
import Foundation

/// Which values are left to the camera.
struct ExposureMix: Hashable, Sendable {
    var isIrisAuto: Bool
    var isShutterAuto: Bool
    var isISOAuto: Bool

    init(_ request: ExposureRequest) {
        isIrisAuto = request.aperture == .auto
        isShutterAuto = request.shutterSeconds == .auto
        isISOAuto = request.iso == .auto
    }

    var isAllAuto: Bool { isIrisAuto && isShutterAuto && isISOAuto }
    var isAllManual: Bool { !isIrisAuto && !isShutterAuto && !isISOAuto }
}

/// The three values in the form the iOS call takes them, constants for "auto" and "stay" included.
private struct ExposureValues {
    var aperture: Float
    var duration: CMTime
    var iso: Float
}

/// Exposure, focus and white balance. Each has a gate that lets only the newest request through.
extension CaptureEngine {
    func set(exposure: ExposureRequest) {
        wantedExposure = exposure
        // An old answer must not be mistaken for the answer to this request.
        if state.value.exposureChange != nil || state.value.exposureSettledPTS != nil {
            state.update {
                $0.exposureChange = nil
                $0.exposureSettledPTS = nil
            }
        }
        if acceptsControls { submit(exposure) }
    }

    func set(focus: FocusRequest) {
        wantedFocus = focus
        if acceptsControls { submit(focus) }
    }

    func set(whiteBalance: WhiteBalanceRequest) {
        wantedWhiteBalance = whiteBalance
        guard !holdsWhiteBalance else {
            say("White balance is locked during a RAW take. The change comes after it.")
            return
        }
        if acceptsControls { submit(whiteBalance) }
    }

    /// After every start and every new format, because both reset the camera.
    func applyWantedControls() {
        exposureGate.reset()
        focusGate.reset()
        whiteBalanceGate.reset()
        acceptsControls = true
        state.update { $0.exposureSettledPTS = nil }
        publishReadout()
        submit(wantedExposure)
        submit(wantedFocus)
        submit(wantedWhiteBalance)
    }

    // MARK: Exposure

    private func submit(_ wanted: ExposureRequest) {
        if let ticket = exposureGate.submit(wanted) { send(wanted, ticket: ticket) }
    }

    private func send(_ wanted: ExposureRequest, ticket: Int) {
        let now = state.value
        guard let device, let capabilities = now.capabilities else {
            exposureLanded(ticket, at: nil)
            return
        }
        let frame = now.mode?.video.map { 1 / $0.rate.value }
        let clamped = wanted.clamped(to: capabilities, longestShutter: frame)
        let readout = readout(of: device)
        // Each pass that fails takes one mix out, and there are eight.
        for _ in 0..<8 {
            let resolution = resolveExposure(clamped, readout: readout, lastAccepted: now.exposure) {
                values(for: $0, on: device, readout: readout) != nil
            }
            guard !resolution.wasRefused else {
                Log.warning(.camera, "exposure refused", ["wanted": "\(clamped)"])
                state.update {
                    $0.exposure = resolution.request
                    $0.requestedExposure = wanted
                    $0.exposureChange = resolution
                }
                exposureLanded(ticket, at: nil)
                return
            }
            do {
                try expose(resolution.request, on: device, readout: readout, ticket: ticket)
                state.update {
                    $0.exposure = resolution.request
                    $0.requestedExposure = wanted
                    $0.exposureChange = resolution.request == clamped ? nil : resolution
                }
                return
            } catch {
                // iOS said yes and then raised an exception, or the device couldn't be locked.
                Log.error(.camera, "exposure failed", ["request": "\(resolution.request)", "error": "\(error)"])
                guard error is ObjCError, !ExposureMix(resolution.request).isAllAuto else { break }
                refusedMixes.insert(ExposureMix(resolution.request))
            }
        }
        state.update {
            $0.exposureChange = ExposureResolution(request: $0.exposure, wasRefused: true)
            $0.requestedExposure = wanted
        }
        exposureLanded(ticket, at: nil)
    }

    private func expose(_ request: ExposureRequest, on device: AVCaptureDevice, readout: CameraReadout, ticket: Int) throws {
        let mix = ExposureMix(request)
        try locked(device) {
            // With nothing on auto the bias only moves the meter, which should then show the plain difference.
            let bias = mix.isAllManual ? 0
                : min(max(Float(request.biasEV), device.minExposureTargetBias), device.maxExposureTargetBias)
            if bias != device.exposureTargetBias {
                try ObjC.catching("setExposureTargetBias") { device.setExposureTargetBias(bias, completionHandler: nil) }
            }
            if mix.isAllAuto {
                try limitAutomaticShutter(to: nil, on: device)
                try ObjC.catching("exposureMode") { device.exposureMode = .continuousAutoExposure }
                return
            }
            guard let values = values(for: request, on: device, readout: readout) else {
                throw ObjCError(call: "supportsExposureModeCustom", exception: "none", reason: "changed its mind")
            }
            // While iris or ISO run by themselves, iOS cuts a manual shutter to this limit.
            let manual = request.shutterSeconds.manualValue.map { shutterTime($0, on: device) }
            try limitAutomaticShutter(to: mix.isAllManual ? nil : manual, on: device)
            try ObjC.catching("setExposureModeCustom") {
                device.setExposureModeCustom(lensAperture: values.aperture, duration: values.duration, iso: values.iso) { @Sendable [weak self] time in
                    Task { [weak self] in await self?.exposureLanded(ticket, at: time) }
                }
            }
        }
        if mix.isAllAuto {
            exposureLanded(ticket, at: nil)
        } else {
            // A handler that never comes must not block the dial for good.
            let patience = 1 + max(readout.shutterSeconds, request.shutterSeconds.manualValue ?? 0)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(patience))
                await self?.exposureLanded(ticket, at: nil)
            }
        }
    }

    /// The first form of a request that iOS accepts, or nil: plain numbers, and then "stay" for what doesn't change.
    /// Never the older call without an iris. On iOS 27 it means "lock the iris where it is".
    private func values(for request: ExposureRequest, on device: AVCaptureDevice, readout: CameraReadout) -> ExposureValues? {
        let format = device.activeFormat
        let mix = ExposureMix(request)
        guard !refusedMixes.contains(mix) else { return nil }
        let numbers = ExposureValues(
            aperture: request.aperture.manualValue.map { aperture($0, on: device) } ?? AVCaptureDevice.autoLensAperture,
            duration: request.shutterSeconds.manualValue.map { shutterTime($0, on: device) } ?? AVCaptureDevice.autoExposureDuration,
            iso: request.iso.manualValue.map { min(max(Float($0), format.minISO), format.maxISO) } ?? AVCaptureDevice.autoISO)
        if isSupported(numbers, by: format) { return numbers }

        var staying = numbers
        if stays(request.aperture, readout.aperture) { staying.aperture = AVCaptureDevice.currentLensAperture }
        if stays(request.shutterSeconds, readout.shutterSeconds) {
            staying.duration = AVCaptureDevice.currentExposureDuration
        }
        if stays(request.iso, readout.iso) { staying.iso = AVCaptureDevice.currentISO }
        return isSupported(staying, by: format) ? staying : nil
    }

    /// The live value decides, or "stay" would freeze an iris that is still on its way.
    private func stays(_ wanted: Setting<Double>, _ live: Double) -> Bool {
        guard let value = wanted.manualValue else { return false }
        return abs(value - live) <= abs(live) * 0.002
    }

    private func isSupported(_ values: ExposureValues, by format: AVCaptureDevice.Format) -> Bool {
        (try? ObjC.catching("supportsExposureModeCustom") {
            format.supportsExposureModeCustom(lensAperture: values.aperture, duration: values.duration, iso: values.iso)
        }) ?? false
    }

    /// Compared as `CMTime`, so that rounding can't push it past an end.
    private func shutterTime(_ seconds: Double, on device: AVCaptureDevice) -> CMTime {
        let format = device.activeFormat
        var longest = format.maxExposureDuration
        if let rate = state.value.mode?.video?.rate { longest = CMTimeMinimum(longest, rate.frameDuration) }
        let wanted = CMTime(seconds: seconds, preferredTimescale: 1_000_000_000)
        return CMTimeMaximum(format.minExposureDuration, CMTimeMinimum(wanted, longest))
    }

    private func aperture(_ value: Double, on device: AVCaptureDevice) -> Float {
        let format = device.activeFormat
        // A fixed iris has one f-number and may report no range.
        guard format.minLensAperture > 0, format.maxLensAperture > format.minLensAperture else { return device.lensAperture }
        return min(max(Float(value), format.minLensAperture), format.maxLensAperture)
    }

    private func limitAutomaticShutter(to time: CMTime?, on device: AVCaptureDevice) throws {
        try ObjC.catching("activeMaxExposureDuration") { device.activeMaxExposureDuration = time ?? .invalid }
    }

    /// `time` is on the camera's own clock. nil = it was taken at once, or iOS never answered.
    private func exposureLanded(_ ticket: Int, at time: CMTime?) {
        guard exposureGate.isInFlight(ticket) else { return }
        if let next = exposureGate.landed(ticket) {
            submit(next)
            return
        }
        if let time, time.isValid, let from = videoInput?.ports.first?.clock, let to = session.synchronizationClock {
            let settled = CMSyncConvertTime(time, from: from, to: to).seconds
            if settled.isFinite { state.update { $0.exposureSettledPTS = settled } }
        }
        // A shutter as long as the frame can make iOS stretch the frame, and the rate would drift.
        // In photo mode that is welcome: a second of light matters more than a smooth preview.
        if let device, let rate = state.value.mode?.rate, device.activeVideoMaxFrameDuration != rate.frameDuration,
           state.value.mode?.video != nil || (state.value.exposure.shutterSeconds.manualValue ?? 0) <= 1 / rate.value {
            Log.warning(.camera, "iOS changed the frame time", ["seconds": device.activeVideoMaxFrameDuration.seconds])
            do {
                try locked(device) { try setFrameDurations(rate, on: device) }
            } catch {
                Log.error(.camera, "frame time not restored", ["error": "\(error)"])
            }
        }
    }

    // MARK: Focus

    private func submit(_ request: FocusRequest) {
        if let ticket = focusGate.submit(request) { send(request, ticket: ticket) }
    }

    private func send(_ request: FocusRequest, ticket: Int) {
        guard let device else {
            focusLanded(ticket)
            return
        }
        do {
            let waits = try locked(device) { try focus(request, on: device, ticket: ticket) }
            state.update { $0.focus = request }
            guard waits else {
                focusLanded(ticket)
                return
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                await self?.focusLanded(ticket)
            }
        } catch {
            Log.error(.camera, "focus failed", ["request": "\(request)", "error": "\(error)"])
            focusLanded(ticket)
        }
    }

    /// True when a completion handler will release the gate.
    private func focus(_ request: FocusRequest, on device: AVCaptureDevice, ticket: Int) throws -> Bool {
        switch request {
        case .continuous:
            guard device.isFocusModeSupported(.continuousAutoFocus) else { return false }
            try setFocusPoint(CGPoint(x: 0.5, y: 0.5), on: device)
            try ObjC.catching("focusMode") { device.focusMode = .continuousAutoFocus }
            return false
        case .point(let point):
            guard device.isFocusModeSupported(.autoFocus) else { return false }
            try setFocusPoint(CGPoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1)), on: device)
            try ObjC.catching("focusMode") { device.focusMode = .autoFocus }
            return false
        case .manual(let position):
            guard device.isLockingFocusWithCustomLensPositionSupported else {
                say("This lens can't be focused by hand.")
                throw ObjCError(call: "setFocusModeLocked", exception: "none", reason: "not supported")
            }
            let position = position.isFinite ? Float(min(max(position, 0), 1)) : 1
            try ObjC.catching("setFocusModeLocked") {
                device.setFocusModeLocked(lensPosition: position) { @Sendable [weak self] _ in
                    Task { [weak self] in await self?.focusLanded(ticket) }
                }
            }
            return true
        }
    }

    private func setFocusPoint(_ point: CGPoint, on device: AVCaptureDevice) throws {
        guard device.isFocusPointOfInterestSupported else { return }
        try ObjC.catching("focusPointOfInterest") { device.focusPointOfInterest = point }
    }

    private func focusLanded(_ ticket: Int) {
        if let next = focusGate.landed(ticket) { submit(next) }
    }

    // MARK: White balance

    private func submit(_ request: WhiteBalanceRequest) {
        if let ticket = whiteBalanceGate.submit(request) { send(request, ticket: ticket) }
    }

    private func send(_ request: WhiteBalanceRequest, ticket: Int) {
        guard let device else {
            whiteBalanceLanded(ticket)
            return
        }
        do {
            let waits = try locked(device) { try balance(request, on: device, ticket: ticket) }
            state.update { $0.whiteBalance = request }
            guard waits else {
                whiteBalanceLanded(ticket)
                return
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                await self?.whiteBalanceLanded(ticket)
            }
        } catch {
            Log.error(.camera, "white balance failed", ["request": "\(request)", "error": "\(error)"])
            whiteBalanceLanded(ticket)
        }
    }

    private func balance(_ request: WhiteBalanceRequest, on device: AVCaptureDevice, ticket: Int) throws -> Bool {
        let landed: @Sendable (CMTime) -> Void = { [weak self] _ in
            Task { [weak self] in await self?.whiteBalanceLanded(ticket) }
        }
        switch request {
        case .auto:
            guard device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) else { return false }
            try ObjC.catching("whiteBalanceMode") { device.whiteBalanceMode = .continuousAutoWhiteBalance }
            return false
        case .lockCurrent:
            guard device.isWhiteBalanceModeSupported(.locked) else { return false }
            try ObjC.catching("whiteBalanceMode") { device.whiteBalanceMode = .locked }
            return false
        case .manual(let kelvin, let tint):
            guard device.isLockingWhiteBalanceWithCustomDeviceGainsSupported else {
                throw ObjCError(call: "setWhiteBalanceModeLocked", exception: "none", reason: "not supported")
            }
            let values = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(
                temperature: Float(min(max(kelvin, 2500), 10_000)), tint: Float(min(max(tint, -150), 150)))
            do {
                try ObjC.catching("setWhiteBalanceModeLocked") {
                    device.setWhiteBalanceModeLocked(whiteBalanceTemperatureAndTintValues: values, handler: landed)
                }
            } catch {
                // Outside what the sensor can do. The gains can be brought back into range, the temperature can't.
                var gains = try ObjC.catching("deviceWhiteBalanceGains") { device.deviceWhiteBalanceGains(for: values) }
                let most = device.maxWhiteBalanceGain
                gains.redGain = min(max(gains.redGain, 1), most)
                gains.greenGain = min(max(gains.greenGain, 1), most)
                gains.blueGain = min(max(gains.blueGain, 1), most)
                try ObjC.catching("setWhiteBalanceModeLocked gains") {
                    device.setWhiteBalanceModeLocked(with: gains, completionHandler: landed)
                }
            }
            return true
        }
    }

    private func whiteBalanceLanded(_ ticket: Int) {
        if let next = whiteBalanceGate.landed(ticket), !holdsWhiteBalance { submit(next) }
    }

    /// A RAW file carries one white balance for the whole take, so it has to stand still before the take starts.
    func lockWhiteBalance() async throws {
        holdsWhiteBalance = true
        guard let device else { throw CameraError.notRunning }
        let wasLocked = device.whiteBalanceMode == .locked
        if !wasLocked {
            try locked(device) {
                try ObjC.catching("whiteBalanceMode") { device.whiteBalanceMode = .locked }
            }
        }
        let deadline = ContinuousClock.now + .seconds(1)
        while device.whiteBalanceMode != .locked || device.isAdjustingWhiteBalance {
            guard ContinuousClock.now < deadline else { throw CameraError.whiteBalanceNotLocked }
            try await Task.sleep(for: .milliseconds(10))
        }
        // The frames already on their way still say that it wasn't locked, and one of them ends a RAW file: error -11891.
        if !wasLocked { try await Task.sleep(for: .milliseconds(300)) }
        state.update { if $0.whiteBalance == .auto { $0.whiteBalance = .lockCurrent } }
    }

    func releaseWhiteBalance() {
        guard holdsWhiteBalance else { return }
        holdsWhiteBalance = false
        if acceptsControls { submit(wantedWhiteBalance) }
    }

    // MARK: Reading back

    /// Handlers run on whatever thread iOS likes. `@Sendable` keeps Swift from tying them to this actor's queue,
    /// which would crash there.
    func observeDevice(_ device: AVCaptureDevice) {
        func follow<Value>(_ path: KeyPath<AVCaptureDevice, Value>) -> NSKeyValueObservation {
            device.observe(path) { @Sendable [weak self] _, _ in self?.readoutChanged() }
        }
        deviceObservers = [
            follow(\.lensAperture), follow(\.exposureDuration), follow(\.iso), follow(\.lensPosition),
            follow(\.deviceWhiteBalanceGains), follow(\.exposureTargetOffset), follow(\.isAdjustingFocus),
            device.observe(\.systemPressureState, options: [.initial, .new]) { @Sendable [events] device, _ in
                events.yield(.pressure(ThermalLevel(device.systemPressureState.level)))
            },
        ]
    }

    func stopObservingDevice() {
        deviceObservers.forEach { $0.invalidate() }
        deviceObservers = []
    }

    /// Called for every small change, up to several times a frame. Fifteen looks a second are enough for a screen.
    private nonisolated func readoutChanged() {
        let isFirst = isReadoutPending.withLock { isPending in
            defer { isPending = true }
            return !isPending
        }
        guard isFirst else { return }
        queue.asyncAfter(deadline: .now() + 1.0 / 15) { [weak self] in
            guard let self else { return }
            self.isReadoutPending.withLock { $0 = false }
            self.assumeIsolated { $0.publishReadout() }
        }
    }

    private func publishReadout() {
        guard let device else { return }
        let new = readout(of: device)
        hub.setReadout(new, lens: state.value.stop.lens)
        guard new != state.value.readout else { return }
        state.update { $0.readout = new }
    }

    private func readout(of device: AVCaptureDevice) -> CameraReadout {
        let old = state.value.readout
        var kelvin = old?.kelvin ?? 5600, tint = old?.tint ?? 0
        let gains = device.deviceWhiteBalanceGains
        let allowed = 1...max(1, device.maxWhiteBalanceGain)
        // Outside this range the conversion raises an exception, and before the first frame the gains are zero.
        if [gains.redGain, gains.greenGain, gains.blueGain].allSatisfy(allowed.contains),
           let values = try? ObjC.catching("temperatureAndTintValues", { device.temperatureAndTintValues(for: gains) }) {
            kelvin = Double(values.temperature)
            tint = Double(values.tint)
        }
        func number(_ value: Double, _ fallback: Double?) -> Double { value.isFinite ? value : fallback ?? 0 }
        return CameraReadout(aperture: number(Double(device.lensAperture), old?.aperture),
                             shutterSeconds: number(device.exposureDuration.seconds, old?.shutterSeconds),
                             iso: number(Double(device.iso), old?.iso),
                             lensPosition: number(Double(device.lensPosition), old?.lensPosition),
                             kelvin: kelvin, tint: tint,
                             meterOffsetEV: number(Double(device.exposureTargetOffset), old?.meterOffsetEV),
                             isFocusing: device.isAdjustingFocus)
    }
}
