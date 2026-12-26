import CamCore
import Foundation

/// The only code that starts and stops takes. It connects the camera with the files on the disk, and `TakesModel` decides when.
@MainActor final class TakeCoordinator {
    struct Finished: Sendable {
        var take: LibraryTake?          // nil = there is no file
        var result: TakeResult
        /// Something went wrong around the take that isn't in its result.
        var problem: String?
    }

    /// Set from the moment the camera has the take until its details are complete.
    private(set) var running: TakePlace?
    let exposures = TakeExposures()

    private let camera: any CameraControlling
    private let store: TakeStore
    private let tools: TakeTools
    private let drives: any ExternalDriveProviding
    /// Every take of this run of the app. Whatever else has no ending is from an earlier one.
    private var ownIDs: Set<UUID> = []

    init(camera: any CameraControlling, store: TakeStore, tools: TakeTools, drives: any ExternalDriveProviding) {
        self.camera = camera
        self.store = store
        self.tools = tools
        self.drives = drives
    }

    // MARK: Start and stop

    /// Returns what went wrong with the details, if anything. Throws if there is no take.
    /// With `onDrive`, iOS picks the file on the drive.
    func start(_ draft: TakeSidecar, onDrive: Bool) async throws -> String? {
        ownIDs.insert(draft.plan.id)
        let file = onDrive ? try await drives.nextMovie() : nil
        let place: TakePlace
        do {
            place = try await store.open(draft, on: file)
        } catch {
            if let file { drives.close(file.url) }
            throw error
        }
        exposures.begin()
        running = place
        do {
            try await camera.startRecording(place.record.plan, to: place.movie)
        } catch {
            running = nil
            _ = exposures.end()
            if let file { drives.close(file.url) }
            // The record stays, because the app deletes nothing by itself. Without a movie the library doesn't show it.
            await close(place, with: Self.nothing(place.record, reason: "error: not started: \(error)"))
            throw error
        }
        return place.problem
    }

    func stop(reason: String) async -> Finished? {
        guard let place = running else { return nil }
        do {
            return await finish(try await camera.stopRecording(reason: reason))
        } catch {
            // The camera has lost the take, so the file is all there is.
            Log.error(.record, "no result for the take", ["error": "\(error)"])
            guard let place = take(place.record.plan.id) else { return nil }
            if let file = place.record.drive {
                // Whatever the file holds is measured the way it is after a crash.
                defer { drives.close(place.movie) }
                var record = place.record
                record.exposures = exposures.end()
                if await isGone(file, movie: place.movie, hadPicture: true) {
                    let result = Self.nothing(record, reason: TakeResult.driveLost)
                    await close(TakePlace(record: record, movie: place.movie, sidecar: place.sidecar), with: result)
                    record.result = result
                    return Finished(take: TakeStore.driveTake(record, sidecar: place.sidecar), result: result, problem: nil)
                }
                let result = await recover(UnfinishedTake(record: record, sidecar: place.sidecar, movie: place.movie),
                                           exposures: record.exposures)
                record.result = result
                return Finished(take: TakeStore.driveTake(record, sidecar: place.sidecar), result: result,
                                problem: result.hasPicture ? nil : error.localizedDescription)
            }
            let movie = await store.exists(place.movie) ? place.movie : nil
            let result = await recover(UnfinishedTake(record: place.record, sidecar: place.sidecar, movie: movie),
                                       exposures: exposures.end())
            return Finished(take: movie == nil ? nil : await store.item(for: place.movie), result: result,
                            problem: result.hasPicture ? nil : error.localizedDescription)
        }
    }

    /// Completes the details. nil if this take was completed already, or if it is another one.
    func finish(_ result: TakeResult) async -> Finished? {
        guard var place = take(result.plan.id) else { return nil }
        let noted = exposures.end()
        if let first = result.firstFrame {
            place.record.exposures = noted.during(start: first.ptsSeconds, seconds: result.durationSeconds)
            if place.record.exposures.isEmpty { place.record.exposures.note(first) }
        }
        if let file = place.record.drive { return await finishOnDrive(place, file: file, result: result) }
        let problem = await close(place, with: result)
        guard await store.exists(place.movie) else { return Finished(take: nil, result: result, problem: problem) }
        return Finished(take: await store.item(for: place.movie), result: result, problem: problem)
    }

    private func finishOnDrive(_ place: TakePlace, file: DriveFile, result: TakeResult) async -> Finished {
        defer { drives.close(place.movie) }
        var place = place, result = result
        // Writing often fails before iOS says that the drive is gone.
        if result.isError, result.endReason != TakeResult.driveLost,
           await isGone(file, movie: place.movie, hadPicture: result.hasPicture) {
            result.endReason = TakeResult.driveLost
        } else if result.isError, result.endReason != TakeResult.driveLost, result.hasPicture {
            // The file is what counts, and one that can't be opened gets another try when the drive comes again.
            do { result.durationSeconds = try await tools.inspect(place.movie).seconds } catch {
                result.endReason = "\(TakeEnds.unreadable): \(result.endReason)"
            }
        }
        if file.bookmark == nil, result.endReason != TakeResult.driveLost, result.hasPicture {
            place.record.drive?.bookmark = await drives.bookmark(of: place.movie)
        }
        let problem = await close(place, with: result)
        place.record.result = result
        return Finished(take: TakeStore.driveTake(place.record, sidecar: place.sidecar), result: result, problem: problem)
    }

    /// Waits a moment for the news. A file that vanished says the same.
    private func isGone(_ file: DriveFile, movie: URL, hadPicture: Bool) async -> Bool {
        for _ in 0..<20 {
            if drives.state.drive?.id != file.driveID { return true }
            if hadPicture, await !store.exists(movie) { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// Notes how to find the running take's file on the drive again, as soon as the file is there.
    func bookmarkDriveFile() async {
        guard let place = running, place.record.drive != nil, place.record.drive?.bookmark == nil,
              await store.exists(place.movie), let bookmark = await drives.bookmark(of: place.movie),
              running?.record.plan.id == place.record.plan.id, var record = running?.record else { return }
        record.drive?.bookmark = bookmark
        running?.record = record
        do { try await store.save(record, to: place.sidecar) } catch {
            Log.error(.files, "drive file not noted", ["error": "\(error)"])
        }
    }

    /// Hands out the running take once, so that two ends of one take can't both write it.
    private func take(_ id: UUID) -> TakePlace? {
        guard let place = running, place.record.plan.id == id else { return nil }
        running = nil
        return place
    }

    @discardableResult
    private func close(_ place: TakePlace, with result: TakeResult) async -> String? {
        var record = place.record
        record.result = result
        do {
            try await store.save(record, to: place.sidecar)
            return nil
        } catch {
            Log.error(.files, "take details not completed", ["error": "\(error)"])
            return "The take’s details couldn’t be saved. \(error.localizedDescription)"
        }
    }

    // MARK: After a crash

    /// Completes the takes of earlier runs. Returns the results that are news.
    func recoverAll(_ unfinished: [UnfinishedTake]) async -> [TakeResult] {
        var results: [TakeResult] = []
        // A take of this run counts once it has an ending: its drive may be back.
        for take in unfinished where !ownIDs.contains(take.record.plan.id) || take.record.isFinished {
            if let file = take.record.drive {
                if let result = await recoverFromDrive(take, file: file) { results.append(result) }
                continue
            }
            let result = await recover(take, exposures: take.record.exposures)
            // Nothing new about a take that was looked at before.
            if result.endReason != take.record.result?.endReason { results.append(result) }
        }
        return results
    }

    /// nil = no news, or the drive with this take isn't here.
    private func recoverFromDrive(_ take: UnfinishedTake, file: DriveFile) async -> TakeResult? {
        guard drives.state.isUsable else { return nil }
        var found: URL?
        // The files can take a moment longer than the drive's name.
        for attempt in 0..<6 where found == nil {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(500)) }
            found = await drives.reopen(file)
        }
        let old = take.record.result?.endReason
        if let found {
            defer { drives.close(found) }
            var take = take
            take.movie = found
            let result = await recover(take, exposures: take.record.exposures)
            // Pulled out again meanwhile: nothing was noted, and the next time decides.
            guard await store.exists(found) else { return nil }
            return result.endReason == old ? nil : result
        }
        // Another drive says nothing about this take.
        guard drives.state.drive?.id == file.driveID, old != TakeEnds.notOnDrive else { return nil }
        // What the camera counted stays in the details.
        var result = take.record.result ?? Self.nothing(take.record, reason: "")
        result.endReason = TakeEnds.notOnDrive
        await close(TakePlace(record: take.record, movie: file.url, sidecar: take.sidecar), with: result)
        return result
    }

    /// Keeps the file in every case. Less than a second of video doesn't count as a take.
    private func recover(_ take: UnfinishedTake, exposures: [ExposureEntry]) async -> TakeResult {
        var record = take.record
        record.exposures = exposures
        var result = Self.nothing(record, reason: TakeEnds.noFile)
        result.firstFrame = record.result?.firstFrame
        result.droppedFrames = record.result?.droppedFrames ?? 0
        if let movie = take.movie {
            result.bytes = TakeRules.fileBytes(movie)
            do {
                let facts = try await tools.inspect(movie)
                result.durationSeconds = facts.seconds
                if facts.seconds >= 1 {
                    result.videoFrames = max(1, facts.frames)
                    result.endReason = TakeResult.recovered
                } else {
                    result.endReason = TakeEnds.tooShort
                }
            } catch {
                result.endReason = "\(TakeEnds.unreadable): \(error.localizedDescription)"
            }
        }
        // Renamed or deleted in the library meanwhile. Writing now would undo that.
        if let movie = take.movie, await !store.exists(movie) { return result }
        record.result = result
        Log.warning(.files, "take without an ending", ["file": record.plan.fileName, "reason": result.endReason,
                                                       "seconds": result.durationSeconds, "bytes": result.bytes])
        do { try await store.save(record, to: take.sidecar) } catch {
            Log.error(.files, "recovered take not noted", ["error": "\(error)"])
        }
        return result
    }

    private static func nothing(_ record: TakeSidecar, reason: String) -> TakeResult {
        TakeResult(plan: record.plan, startedAt: record.startedAt, durationSeconds: 0, videoFrames: 0, droppedFrames: 0,
                   failedAppends: 0, bytes: 0, firstFrame: nil, endReason: reason)
    }
}
