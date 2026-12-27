import CamCore
import CoreGraphics
import Foundation
import Synchronization
import os

/// Makes finished pictures from RAW photos, one at a time and in the order they were taken. It waits while a take is
/// recording, while the phone is hot, during the phone test and while the app is in the background, and gives up a photo
/// that is halfway through.
final class PhotoFinisher: PhotoFinishing {
    /// Long enough for the screen of the phone. The full size follows.
    static let previewLongSide = 2048

    private struct State {
        var report: (@MainActor @Sendable (PhotoFinishEvent) -> Void)?
        /// New photos and changed looks.
        var fresh: [URL] = []
        /// Left over from an earlier launch. They wait until nothing is fresh.
        var leftovers: [URL] = []
        var current: (sidecar: URL, stop: DevelopStop, isFresh: Bool)?
        /// They have a half-size picture, and there wasn't enough memory for more.
        var later: Set<URL> = []
        var isInFront = true
        var isRecording = false
        var isCameraHot = false
        var isTesting = false
        var looksAgain = false

        var mayWork: Bool { report != nil && isInFront && !isRecording && !isCameraHot && !isTesting }
    }

    private enum Outcome { case done, later, failed(any Error), stopped }

    /// True while photos wait or are being developed. WP-41 makes its copies when this is false.
    let isBusy = Broadcaster(false)

    private let files: PhotoFiles
    private let folders: AppFolders
    private let settings: SettingsStore
    private let developer: any PhotoDeveloping
    private let availableMemory: @Sendable () -> Int64
    private let endings: DevelopEndings
    private let state = Mutex(State())
    /// Everything slow happens here. Rendering blocks its thread, so this can't be a task.
    private let queue = DispatchQueue(label: "procam.develop", qos: .userInitiated)
    private let watch = Mutex<Task<Void, Never>?>(nil)

    init(files: PhotoFiles, folders: AppFolders, settings: SettingsStore, developer: any PhotoDeveloping,
         availableMemory: @escaping @Sendable () -> Int64 = PhotoFinisher.freeMemory) {
        self.files = files
        self.folders = folders
        self.settings = settings
        self.developer = developer
        self.availableMemory = availableMemory
        endings = DevelopEndings(folders: folders)
    }

    deinit { watch.withLock { $0 }?.cancel() }

    // MARK: PhotoFinishing

    func start(report: @escaping @MainActor @Sendable (PhotoFinishEvent) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            let found = self.leftOver()
            self.state.withLock { state in
                state.leftovers = found.filter { !state.fresh.contains($0) }
                state.report = report
            }
            self.advance()
        }
    }

    func photoChanged(_ sidecar: URL) {
        // A new try. On the queue, because it may write a file, and it gets there before the photo does.
        queue.async { [endings] in endings.forget(sidecar) }
        state.withLock { state in
            state.leftovers.removeAll { $0 == sidecar }
            state.later.remove(sidecar)
            // The one that is being developed may have the old look, so it starts over.
            if state.current?.sidecar == sidecar { state.current?.stop.stop() }
            if !state.fresh.contains(sidecar) { state.fresh.append(sidecar) }
        }
        advance()
    }

    // MARK: When to wait

    /// Follows the camera, to stay out of the way of takes and heat.
    func follow(_ camera: any CameraControlling) {
        let task = Task { [weak self] in
            for await snapshot in await camera.snapshots() {
                guard let self else { return }
                self.change { state in
                    state.isRecording = switch snapshot.recording {
                    case .idle, .failed: false
                    case .arming, .recording, .finishing: true
                    }
                    // Without a running camera the last value is old.
                    state.isCameraHot = snapshot.phase == .running && snapshot.thermal.stopsDeveloping
                }
            }
        }
        let old = watch.withLock { watch in
            defer { watch = task }
            return watch
        }
        old?.cancel()
    }

    /// The phone test measures how fast the phone is, so nothing else may work meanwhile.
    func testChanged(isOpen: Bool) { change { $0.isTesting = isOpen } }

    /// iOS stops the GPU work of an app in the background.
    func sceneChanged(isInFront: Bool) {
        change { state in
            // iOS may end an app that sleeps in the background, and that isn't the photo's fault.
            if !isInFront, let current = state.current?.sidecar {
                DispatchQueue.global(qos: .userInitiated).async { [endings] in endings.end(current) }
            }
            if isInFront, !state.isInFront {
                // Another try for the full size of these.
                state.leftovers += state.later.sorted { $0.path < $1.path }
                state.later = []
            }
            state.isInFront = isInFront
        }
    }

    private func change(_ change: (inout State) -> Void) {
        state.withLock { state in
            change(&state)
            if !state.mayWork { state.current?.stop.stop() }
        }
        advance()
    }

    // MARK: The line

    /// Starts the next photo if nothing is in the way. Call it after every change.
    private func advance() {
        // The camera only tells about heat while it runs.
        let isPhoneHot = ThermalLevel(ProcessInfo.processInfo.thermalState).stopsDeveloping
        var looksAgain = false
        let next: (sidecar: URL, stop: DevelopStop, isFresh: Bool)? = state.withLock { state in
            guard state.mayWork, state.current == nil else { return nil }
            let isFresh = !state.fresh.isEmpty
            guard isFresh || !state.leftovers.isEmpty else { return nil }
            if isPhoneHot {
                looksAgain = !state.looksAgain
                state.looksAgain = true
                return nil
            }
            let next = (sidecar: isFresh ? state.fresh.removeFirst() : state.leftovers.removeFirst(),
                        stop: DevelopStop(), isFresh: isFresh)
            state.current = next
            return next
        }
        updateBusy()
        if looksAgain {
            queue.asyncAfter(deadline: .now() + 10) { [weak self] in
                self?.state.withLock { $0.looksAgain = false }
                self?.advance()
            }
        }
        guard let next else { return }
        queue.async { [weak self] in
            guard let self else { return }
            let outcome = autoreleasepool { self.finish(next.sidecar, stop: next.stop, isFresh: next.isFresh) }
            self.ended(next.sidecar, outcome, wasFresh: next.isFresh)
        }
    }

    private func ended(_ sidecar: URL, _ outcome: Outcome, wasFresh: Bool) {
        if case .failed(let error) = outcome {
            Log.error(.photo, "photo not developed", ["file": sidecar.lastPathComponent, "error": "\(error)"])
            report(.failed(sidecar, error.localizedDescription))
        }
        let isIdle = state.withLock { state in
            state.current = nil
            switch outcome {
            case .stopped where !state.fresh.contains(sidecar):
                // Back to where it was in the line.
                if wasFresh { state.fresh.insert(sidecar, at: 0) } else { state.leftovers.insert(sidecar, at: 0) }
            case .later where !state.fresh.contains(sidecar):
                state.later.insert(sidecar)
            default: break
            }
            return state.fresh.isEmpty && state.leftovers.isEmpty
        }
        if isIdle { developer.rest() }
        advance()
    }

    private func updateBusy() {
        // Inside the lock of the broadcaster, so that two queues can't leave the older answer behind.
        isBusy.update { busy in
            busy = state.withLock { $0.current != nil || !$0.fresh.isEmpty || !$0.leftovers.isEmpty }
        }
    }

    private func report(_ event: PhotoFinishEvent) {
        guard let report = state.withLock({ $0.report }) else { return }
        // Not a task, because the order counts.
        DispatchQueue.main.async { MainActor.assumeIsolated { report(event) } }
    }

    // MARK: One photo, on `queue`

    private func finish(_ sidecar: URL, stop: DevelopStop, isFresh: Bool) -> Outcome {
        let photo: PhotoSidecar
        do { photo = try PhotoSidecar(jsonData: Data(contentsOf: sidecar)) } catch {
            // Deleted meanwhile, which is fine.
            guard FileManager.default.fileExists(atPath: sidecar.path(percentEncoded: false)) else { return .done }
            return .failed(error)
        }
        guard photo.needsFinishing, photo.mode != .heif48 else {
            // The look may be back to what the file shows already, after a preview of another one.
            if isFresh, photo.finished != nil { report(.finished(sidecar)) }
            return .done
        }
        let job = DevelopJob(raw: Self.sibling(photo.fileName, of: sidecar), sidecar: photo)
        guard FileManager.default.fileExists(atPath: job.raw.path(percentEncoded: false)) else {
            Log.warning(.photo, "photo without its RAW file", ["file": photo.fileName])
            return isFresh ? .failed(DevelopError.unreadable) : .done
        }

        let hasHalfSize = photo.finished.map { $0.isHalfSize && $0.look == photo.look && $0.framing == photo.framing } ?? false
        let native = Self.size(of: photo), memory = availableMemory()
        let size = DevelopPlan.size(width: native.width, height: native.height, availableBytes: memory,
                                    endings: endings.count(sidecar), hasHalfSize: hasHalfSize)
        switch size {
        case .never:
            Log.warning(.photo, "photo left alone, it ended the app twice", ["file": photo.fileName])
            // Also at a launch, so that the viewer stops waiting and offers another try.
            return .failed(DevelopError.keepsEndingTheApp)
        case .later:
            Log.info(.photo, "not enough memory to develop", ["file": photo.fileName, "free": memory])
            if isFresh { report(hasHalfSize ? .finished(sidecar) : .failed(sidecar, DevelopError.waitsForMemory.localizedDescription)) }
            return .later
        case .full, .half: break
        }

        let format = settings.value.finishedPhotoFormat
        let temporary = Self.sibling(".\(photo.fileName)\(Self.temporaryEnding)", of: sidecar)
        defer { try? FileManager.default.removeItem(at: temporary) }
        endings.begin(sidecar)
        defer { endings.end(sidecar) }
        do {
            try stop.check()
            report(.started(sidecar))
            // Somebody may be looking at this one.
            if isFresh, !hasHalfSize {
                report(.preview(sidecar, try developer.preview(job, longSide: Self.previewLongSide, stop: stop)))
            }
            let start = ContinuousClock.now
            try developer.write(job, isHalfSize: size == .half, as: format, to: temporary, stop: stop)
            let took = start.duration(to: .now) / .seconds(1)
            // iOS may refuse the GPU in the background without an error, and then the file isn't to be trusted.
            try stop.check()
            guard try putInPlace(temporary, for: sidecar, job, format, seconds: took, isHalfSize: size == .half) else { return .done }
            Log.info(.photo, "photo developed", [
                "file": photo.fileName, "look": photo.look?.id ?? "none", "seconds": took, "half": size == .half,
                "freeBefore": memory, "freeAfter": availableMemory(),
            ])
            if size == .full { endings.forget(sidecar) }
            report(.finished(sidecar))
            return size == .half ? .later : .done
        } catch {
            // The GPU refuses its work once the app is in the background, so an error after a stop means nothing.
            if stop.isStopped { return .stopped }
            guard FileManager.default.fileExists(atPath: sidecar.path(percentEncoded: false)) else { return .done }
            return .failed(error)
        }
    }

    /// False if the photo was deleted, or its look changed while it was being rendered. Then the picture is thrown away:
    /// whoever changed the look also called `photoChanged`.
    private func putInPlace(_ picture: URL, for sidecar: URL, _ job: DevelopJob, _ format: FinishedPhotoFormat,
                            seconds: Double, isHalfSize: Bool) throws -> Bool {
        struct Outdated: Error {}
        guard let name = TakeName(fileName: sidecar.lastPathComponent) else { throw DevelopError.notWritten(sidecar.lastPathComponent) }
        // A photo has one finished picture, so a file with this name can only be an older one of its own.
        let fileName = name.finished(lookID: job.sidecar.look?.id ?? "normal", existing: [], ending: format == .jpeg ? ".jpg" : nil)
        var old: String?
        do {
            let photo = try files.change(sidecar) { photo in
                guard photo.look == job.sidecar.look, photo.framing == job.sidecar.framing, photo.wantsFinished else { throw Outdated() }
                old = photo.finished?.fileName
                try Self.replace(Self.sibling(fileName, of: sidecar), with: picture)
                photo.finished = .init(fileName: fileName, look: job.sidecar.look, madeAt: .now, seconds: seconds, isHalfSize: isHalfSize,
                                        framing: job.sidecar.framing)
            }
            // Only now that the sidecar names the new one. And never the RAW file, whatever the sidecar says.
            if let old, old != fileName, old != photo.fileName {
                try? FileManager.default.removeItem(at: Self.sibling(old, of: sidecar))
            }
            return true
        } catch is Outdated {
            return false
        } catch {
            if !FileManager.default.fileExists(atPath: sidecar.path(percentEncoded: false)) { return false }
            throw error
        }
    }

    // MARK: Files

    private static let temporaryEnding = ".develop"

    /// Photos of all days that still need a picture, the oldest first. Also removes what a crash left behind.
    private func leftOver() -> [URL] {
        var found: [URL] = []
        do {
            let root = try folders.allPhotos(), manager = FileManager.default
            for day in try manager.contentsOfDirectory(atPath: root.path(percentEncoded: false)).sorted() {
                let folder = root.appending(path: day, directoryHint: .isDirectory)
                guard let names = try? manager.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) else { continue }
                for name in names.sorted() {
                    // Built like `PhotoPlace.sidecar`, so that both name a photo by the same URL.
                    let file = folder.appending(path: name, directoryHint: .notDirectory)
                    if name.hasSuffix(Self.temporaryEnding) {
                        try? manager.removeItem(at: file)
                    } else if name.hasSuffix(".json"), TakeName(fileName: name)?.series == .photo,
                              let photo = try? PhotoSidecar(jsonData: Data(contentsOf: file)), photo.needsFinishing {
                        found.append(file)
                    }
                }
            }
        } catch {
            Log.error(.photo, "photos not searched", ["error": "\(error)"])
        }
        if !found.isEmpty { Log.info(.photo, "photos left to develop", ["count": found.count]) }
        return found
    }

    private static func sibling(_ name: String, of sidecar: URL) -> URL {
        // Only the last part, so a damaged sidecar can't lead out of the folder.
        sidecar.deletingLastPathComponent().appending(path: (name as NSString).lastPathComponent, directoryHint: .notDirectory)
    }

    /// In one step: there is always either the old picture or the new one.
    private static func replace(_ url: URL, with new: URL) throws {
        guard rename(new.path(percentEncoded: false), url.path(percentEncoded: false)) == 0 else {
            throw DevelopError.notWritten(String(cString: strerror(errno)))
        }
    }

    private static func size(of photo: PhotoSidecar) -> (width: Int, height: Int) {
        if photo.width > 0, photo.height > 0 { return (photo.width, photo.height) }
        return photo.mode == .bayer12 ? (4032, 3024) : (8064, 6048)
    }

    /// What iOS still lets the app use. The Simulator has no such limit and answers 0.
    static func freeMemory() -> Int64 {
        #if targetEnvironment(simulator)
        .max
        #else
        Int64(os_proc_available_memory())
        #endif
    }
}

extension ThermalLevel {
    var stopsDeveloping: Bool {
        switch self {
        case .nominal, .fair: false
        case .serious, .critical, .shutdown: true
        }
    }
}

/// Remembers which photo was being developed, in a file, and so notices when the app was ended in the middle of it.
/// Without this, a photo that needs too much memory would end the app at every launch.
private final class DevelopEndings: Sendable {
    private struct State {
        var counts: [String: Int]?
        /// The photo that `begin` counted and nothing has taken back yet.
        var open: String?
    }

    private let folders: AppFolders
    private let state = Mutex(State())

    init(folders: AppFolders) { self.folders = folders }

    func count(_ sidecar: URL) -> Int { state.withLock { read(&$0)[key(sidecar)] ?? 0 } }

    /// Counts this photo as one that ended the app, until `end` says otherwise.
    func begin(_ sidecar: URL) {
        state.withLock { state in
            state.open = key(sidecar)
            change(&state) { $0[key(sidecar), default: 0] += 1 }
        }
    }

    /// Calling it twice does no harm.
    func end(_ sidecar: URL) {
        state.withLock { state in
            guard state.open == key(sidecar) else { return }
            state.open = nil
            change(&state) { counts in
                let count = (counts[key(sidecar)] ?? 0) - 1
                counts[key(sidecar)] = count > 0 ? count : nil
            }
        }
    }

    /// For a new try.
    func forget(_ sidecar: URL) {
        state.withLock { state in
            if state.open == key(sidecar) { state.open = nil }
            change(&state) { $0[key(sidecar)] = nil }
        }
    }

    /// The app's own folder moves with every update, so only the last two parts of the path stay the same.
    private func key(_ sidecar: URL) -> String { sidecar.pathComponents.suffix(2).joined(separator: "/") }

    private func read(_ state: inout State) -> [String: Int] {
        if let known = state.counts { return known }
        let saved = (try? Data(contentsOf: folders.developingFile())).flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) }
        state.counts = saved ?? [:]
        return saved ?? [:]
    }

    private func change(_ state: inout State, _ change: (inout [String: Int]) -> Void) {
        let old = read(&state)
        var new = old
        change(&new)
        guard new != old else { return }
        state.counts = new
        do { try JSONEncoder().encode(new).write(to: folders.developingFile(), options: .atomic) } catch {
            Log.error(.photo, "developing file not written", ["error": "\(error)"])
        }
    }
}
