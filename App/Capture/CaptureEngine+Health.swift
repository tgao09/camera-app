@preconcurrency import AVFoundation
import CamCore
import Foundation
import UIKit

/// Something that happened to the camera, from whatever thread it came.
enum CameraEvent: Sendable {
    case interrupted(AVCaptureSession.InterruptionReason?)
    case interruptionEnded
    case runtimeError(code: Int, text: String)
    case pressure(ThermalLevel)
    case takeFailed(UUID, String)
}

/// Heat, calls and errors, as in the table *Heat, calls, background*.
extension CaptureEngine {
    func observeSession() {
        func on(_ name: Notification.Name, _ event: @escaping @Sendable (Notification) -> CameraEvent) {
            notificationTokens.append(NotificationCenter.default.addObserver(forName: name, object: session, queue: nil) { @Sendable [events] note in
                events.yield(event(note))
            })
        }
        on(AVCaptureSession.wasInterruptedNotification) { note in
            let reason = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber)?.intValue
            return .interrupted(reason.flatMap(AVCaptureSession.InterruptionReason.init(rawValue:)))
        }
        on(AVCaptureSession.interruptionEndedNotification) { _ in .interruptionEnded }
        on(AVCaptureSession.runtimeErrorNotification) { note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            return .runtimeError(code: error?.code ?? 0, text: error?.localizedDescription ?? "The camera stopped.")
        }
    }

    func handle(_ event: CameraEvent) async {
        switch event {
        case .interrupted(let reason): await interrupted(reason)
        case .interruptionEnded: await interruptionEnded()
        case .runtimeError(let code, let text): await sessionFailed(code: code, text: text)
        case .pressure(let level): await pressureChanged(to: level)
        case .takeFailed(let id, let message): await takeFailed(id, message: message)
        }
    }

    /// Shows a line at the top of the screen.
    func say(_ text: String) { state.update { $0.message = CameraMessage(text) } }

    private func interrupted(_ reason: AVCaptureSession.InterruptionReason?) async {
        Log.warning(.camera, "session interrupted", ["reason": reason?.rawValue ?? -1])
        await beginExclusive()
        defer { endExclusive() }
        await endTake(reason: reason == .videoDeviceNotAvailableDueToSystemPressure ? "thermal" : "interrupted")
        // It may be over already, or the app may have left the camera meanwhile.
        guard wantsRunning, session.isInterrupted else { return }
        acceptsControls = false
        state.update { $0.phase = .interrupted(Self.explanation(for: reason)) }
    }

    private func interruptionEnded() async {
        await beginExclusive()
        defer { endExclusive() }
        guard wantsRunning, case .interrupted = state.value.phase, !session.isInterrupted else { return }
        await bringUpWanted()
    }

    private func sessionFailed(code: Int, text: String) async {
        Log.error(.camera, "session error", ["code": code, "error": text])
        await beginExclusive()
        defer { endExclusive() }
        let wasReset = code == AVError.Code.mediaServicesWereReset.rawValue
        // An error from a layout that has been replaced since is old news. After a reset nothing can be trusted.
        guard wasReset || (state.value.phase == .running && !session.isRunning) else { return }
        await endTake(reason: "error: \(text)")
        isConfigured = false
        guard wantsRunning else { return }
        restarts = restarts.filter { $0.duration(to: .now) < .seconds(60) }
        guard restarts.count < 3 else {
            acceptsControls = false
            state.update { $0.phase = .failed(text) }
            return
        }
        restarts.append(.now)
        await bringUpWanted()
    }

    private func pressureChanged(to level: ThermalLevel) async {
        guard level != state.value.thermal else { return }
        Log.info(.camera, "heat changed", ["level": level.rawValue])
        state.update { $0.thermal = level }
        guard level == .critical || level == .shutdown else { return }
        await beginExclusive()
        defer { endExclusive() }
        await endTake(reason: "thermal")
    }

    private static func explanation(for reason: AVCaptureSession.InterruptionReason?) -> String {
        switch reason {
        case .videoDeviceNotAvailableInBackground: "ProCam is in the background."
        case .audioDeviceInUseByAnotherClient: "A call or another app is using the microphone."
        case .videoDeviceInUseByAnotherClient: "Another app is using the camera."
        case .videoDeviceNotAvailableWithMultipleForegroundApps: "iOS allows the camera only when ProCam fills the screen."
        case .videoDeviceNotAvailableDueToSystemPressure: "The phone is too hot. The camera comes back when it has cooled down."
        default: "iOS paused the camera. It comes back by itself."
        }
    }
}

extension ThermalLevel {
    init(_ level: AVCaptureDevice.SystemPressureState.Level) {
        self = switch level {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        case .shutdown: .shutdown
        default: .nominal
        }
    }
}

/// Keeps the app awake for a few seconds in the background, so a take can be closed properly.
@MainActor final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { @Sendable [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    /// iOS ends an app that doesn't give the time back.
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
