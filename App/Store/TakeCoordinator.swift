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
    /// Every take of this run of the app. Whatever else has no ending is from an earlier one.
    private var ownIDs: Set<UUID> = []

    init(camera: any CameraControlling, store: TakeStore, tools: TakeTools) {
        self.camera = camera
        self.store = store
        self.tools = tools
    }

    // MARK: Start and stop

    /// Returns what went wrong with the details, if anything. Throws if there is no take.
    func start(_ draft: TakeSidecar) async throws -> String? {
        ownIDs.insert(draft.plan.id)
        let place = try await store.open(draft)
        exposures.begin()
        running = place
        do {
            try await camera.startRecording(place.record.plan, to: place.movie)
        } catch {
            running = nil
            _ = exposures.end()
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
        let problem = await close(place, with: result)
        guard await store.exists(place.movie) else { return Finished(take: nil, result: result, problem: problem) }
        return Finished(take: await store.item(for: place.movie), result: result, problem: problem)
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
        for take in unfinished where !ownIDs.contains(take.record.plan.id) {
            let result = await recover(take, exposures: take.record.exposures)
            // Nothing new about a take that was looked at before.
            if result.endReason != take.record.result?.endReason { results.append(result) }
        }
        return results
    }

    /// Keeps the file in every case. Less than a second of video doesn't count as a take.
    private func recover(_ take: UnfinishedTake, exposures: [ExposureEntry]) async -> TakeResult {
        var record = take.record
        record.exposures = exposures
        var result = Self.nothing(record, reason: TakeEnds.noFile)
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
