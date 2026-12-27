import CamCore
import Observation

/// The camera as the screens see it. WP-10 owns this file.
@MainActor @Observable final class CameraModel {
    private(set) var snapshot = CameraSnapshot()

    @ObservationIgnored let camera: any CameraControlling
    @ObservationIgnored private let banner: BannerModel
    /// What the person asked for. New requests start here and not at the snapshot, which lags a little:
    /// otherwise a quick change of the iris would undo the ISO set just before.
    @ObservationIgnored private var wantedExposure = ExposureRequest()

    init(camera: any CameraControlling, banner: BannerModel) {
        self.camera = camera
        self.banner = banner
        Task { [weak self] in
            for await snapshot in await camera.snapshots() {
                guard let self else { return }
                self.receive(snapshot)
            }
        }
    }

    private func receive(_ new: CameraSnapshot) {
        let old = snapshot
        snapshot = new
        if let from = old.mode?.video?.rate, let to = new.mode?.video?.rate, from != to {
            // The camera keeps the shutter angle too.
            wantedExposure = ExposureLogic.changingFrameRate(wantedExposure, from: from, to: to)
        }
        // Only the answer to the newest request counts. A late one to an older request must not undo it.
        if new.exposureChange != nil, new.requestedExposure == wantedExposure { wantedExposure = new.exposure }
        if let message = new.message, message.id != old.message?.id { banner.show(message.text) }
    }

    var framesPerSecond: Double {
        if case .video(let mode) = snapshot.mode { mode.rate.value } else { 30 }
    }

    /// Whether the shutter button takes a photo right now. True again while the last photos are still being processed.
    var isCaptureReady: Bool { snapshot.phase == .running && snapshot.photoReadiness == .ready }

    // MARK: Requests. `.auto` gives a value back to the camera.

    func setIris(_ value: Setting<Double>) { changeExposure { $0.aperture = value } }
    func setShutter(seconds: Setting<Double>) { changeExposure { $0.shutterSeconds = seconds } }
    func setShutterAngle(_ degrees: Double) {
        setShutter(seconds: .manual(Shutter.seconds(angle: degrees, fps: framesPerSecond)))
    }
    func setISO(_ value: Setting<Double>) { changeExposure { $0.iso = value } }
    func setBias(_ stops: Double) { changeExposure { $0.biasEV = stops } }
    func setExposure(_ request: ExposureRequest) { changeExposure { $0 = request } }

    func setFocus(_ request: FocusRequest) {
        Task { await camera.set(focus: request) }
    }
    func tapFocus(_ point: UnitPoint2) { setFocus(.point(point)) }

    func setWhiteBalance(_ request: WhiteBalanceRequest) {
        Task { await camera.set(whiteBalance: request) }
    }

    func select(_ stop: FocalStop) async {
        do { try await camera.select(stop) } catch { banner.show(error) }
    }

    func apply(_ mode: CaptureMode, layout: CaptureLayout? = nil) async {
        do { try await camera.apply(mode, layout: layout) } catch { banner.show(error) }
    }

    func set(steadiness: Steadiness) async {
        do { try await camera.set(steadiness: steadiness) } catch { banner.show(error) }
    }

    private func changeExposure(_ change: (inout ExposureRequest) -> Void) {
        change(&wantedExposure)
        let request = wantedExposure
        Task { await camera.set(exposure: request) }
    }
}
