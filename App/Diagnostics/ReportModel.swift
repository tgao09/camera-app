import CamCore
import Foundation
import Observation
import UIKit

/// Notices a crash of the last run, and makes the report file.
@MainActor @Observable final class ReportModel {
    /// The last run didn't end cleanly, and nobody has answered the offer yet.
    var offersReport = false
    /// The test bench and the calibration put their results here.
    @ObservationIgnored let store = ReportStore()

    @ObservationIgnored private let environment: AppEnvironment
    @ObservationIgnored private let calibration: CalibrationModel
    @ObservationIgnored private let marker: RunMarker
    @ObservationIgnored private var hasBeenActive = false

    private struct AppSection: Encodable, Sendable {
        var version = AppInfo.version
        var build = AppInfo.build
        var commit = AppInfo.commit
        var filmEngine: String
        var fakeParts: [String]
    }

    /// Without the drive's name, which can be a person's.
    private struct DriveSection: Encodable, Sendable {
        var access: String
        var freeBytes: Int64?
        var totalBytes: Int64?
        var warnings: [DriveWarning]
        init(_ state: ExternalDriveState) {
            access = state.access.rawValue
            freeBytes = state.drive?.freeBytes
            totalBytes = state.drive?.totalBytes
            warnings = state.drive?.warnings ?? []
        }
    }

    /// WP-30 sets the version of the film engine that is linked in.
    @ObservationIgnored var filmEngineVersion = "none"

    init(environment: AppEnvironment, calibration: CalibrationModel) {
        self.environment = environment
        self.calibration = calibration
        marker = RunMarker(folders: environment.folders)
    }

    // MARK: Start and stop

    func appLaunched() {
        Log.info(.app, "launched", [
            "version": AppInfo.version, "build": AppInfo.build, "commit": AppInfo.commit,
            "model": DeviceInfo.model, "iosBuild": DeviceInfo.iosBuild,
            "fakeParts": environment.fakeParts.joined(separator: ", "),
        ])
        marker.begin()
        let folders = environment.folders
        Task.detached(priority: .utility) {
            do { try folders.createVisible() } catch { Log.error(.files, "folders not created", ["error": "\(error)"]) }
        }
        Task {
            guard let run = await marker.crashedRun() else { return }
            Log.warning(.app, "previousRunCrashed", [
                "startedAt": run.startedAt.formatted(.iso8601), "version": run.version, "build": run.build,
            ])
            offersReport = true
        }
    }

    func appBecameActive() {
        hasBeenActive = true
        marker.begin()
    }

    func appWentToBackground() {
        // The first phase reported at launch can be the background. The marker must stay then.
        guard hasBeenActive else { return }
        marker.end()
        Log.info(.app, "went to the background")
        // Asks iOS for the few milliseconds that the files need.
        let task = UIApplication.shared.beginBackgroundTask(withName: "Save log and settings")
        Task {
            _ = await marker.crashedRun()       // waits until the marker is gone
            await environment.settings.flush()
            await Log.file.flush()
            UIApplication.shared.endBackgroundTask(task)
        }
    }

    /// Swiping the app away can skip the background, and is no crash. Everything must be done when this returns.
    func appWillTerminate() {
        marker.endNow()
        environment.settings.flushNow()
        Log.info(.app, "ended")
        Log.file.flushNow()
    }

    // MARK: The file

    /// Writes the report into `Documents/Reports/`.
    func export() async throws -> URL {
        var basics: [ReportSection: any Encodable & Sendable] = [
            .app: AppSection(filmEngine: filmEngineVersion, fakeParts: environment.fakeParts),
            .device: DeviceInfo.current(),
            .proStorage: environment.proStorage.state,
            .drive: DriveSection(environment.drives.state),
            .settings: environment.settings.value,
            .calibration: calibration.reportEntries,
        ]
        if var camera = await askCamera() {
            basics[.formats] = camera.formats
            camera.formats = []
            basics[.camera] = camera
        } else {
            Log.error(.camera, "no answer for the report")
        }
        basics[.log] = await Log.file.recentProblems()
        let store = store, folders = environment.folders, sections = basics
        return try await Task.detached(priority: .userInitiated) {
            try store.export(to: folders.reports(), basics: sections)
        }.value
    }

    /// Gives up after a while: a camera that hangs is exactly when the report is needed.
    private func askCamera(seconds: Double = 5) async -> CameraDiagnostics? {
        let camera = environment.camera
        let (answers, continuation) = AsyncStream.makeStream(of: CameraDiagnostics.self)
        Task {
            continuation.yield(await camera.diagnostics())
            continuation.finish()
        }
        let limit = Task {
            try? await Task.sleep(for: .seconds(seconds))
            continuation.finish()
        }
        defer { limit.cancel() }
        for await answer in answers { return answer }
        return nil
    }
}
