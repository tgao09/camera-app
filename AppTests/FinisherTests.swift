import CamCore
import CoreGraphics
import Foundation
import Synchronization
import Testing
@testable import ProCam

private struct Broken: Error {}

/// Writes a line of text instead of a picture.
private final class FakeDeveloper: PhotoDeveloping {
    struct State {
        var written: [String] = []          // "P0001_1530_24mm.dng Day half"
        var previews = 0
        var isStuck = false                 // stays in the photo until it is stopped or let go
        var ignoresStop = false
        var stops = 0
        var fails = false
    }
    let state = Mutex(State())

    func preview(_ job: DevelopJob, longSide: Int, stop: DevelopStop) throws -> CGImage {
        state.withLock { $0.previews += 1 }
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = context.makeImage() else { throw Broken() }
        return image
    }

    func write(_ job: DevelopJob, isHalfSize: Bool, as format: FinishedPhotoFormat, to url: URL, stop: DevelopStop) throws {
        let what = "\(job.sidecar.fileName) \(job.sidecar.look?.name ?? "none") \(isHalfSize ? "half" : "full")"
        state.withLock { $0.written.append(what) }
        while state.withLock({ $0.isStuck }) {
            if stop.isStopped { state.withLock { $0.stops += 1 } }
            if !state.withLock({ $0.ignoresStop }) { try stop.check() }
            Thread.sleep(forTimeInterval: 0.002)
        }
        if state.withLock({ $0.fails }) { throw Broken() }
        try Data(what.utf8).write(to: url)
    }

    func rest() {}
}

@MainActor private final class Events {
    var all: [String] = []
    func add(_ event: PhotoFinishEvent) {
        let name = switch event {
        case .started: "started"
        case .preview: "preview"
        case .finished: "finished"
        case .failed: "failed"
        }
        all.append(name)
    }
    func count(_ name: String) -> Int { all.filter { $0 == name }.count }
}

private let day = Look(id: "film.day", name: "Day", kind: .film(FilmSettings(stockID: "a", printID: nil)), strength: 1)
private let night = Look(id: "film.night", name: "Night", kind: .film(FilmSettings(stockID: "b", printID: nil)), strength: 1)

/// A finisher with its own folder.
private struct Bench {
    let folders: AppFolders
    let files: PhotoFiles
    let settings: SettingsStore
    let developer = FakeDeveloper()

    init(_ folders: AppFolders = .temporary()) {
        self.folders = folders
        files = PhotoFiles(folders: folders)
        settings = SettingsStore(folders: folders)
    }
}

/// The memory a finisher believes to have.
private final class Memory: Sendable {
    let bytes = Mutex<Int64>(.max)
}

private func finisher(_ bench: Bench, memory: Memory = Memory()) -> PhotoFinisher {
    PhotoFinisher(files: bench.files, folders: bench.folders, settings: bench.settings, developer: bench.developer,
                  availableMemory: { memory.bytes.withLock { $0 } })
}

extension Bench {
    /// Saves a RAW photo and returns its sidecar.
    fileprivate func shoot(look: Look? = day, wantsFinished: Bool = true) throws -> URL {
        let photo = CapturedPhoto(
            fileData: Data("raw".utf8), mode: .proRAW48,
            info: FrameInfo(ptsSeconds: 1, lens: .wide24, iso: 200, shutterSeconds: 1.0 / 60, aperture: 1.48, infoIsFromFrame: true),
            requested: ExposureRequest(), wasExposureChanged: false, takenAt: .now, stop: .mm24,
            whiteBalance: .init(request: .auto, kelvin: 5600, tint: 0), width: 8064, height: 6048)
        let place = try files.reserve(.mm24)
        try files.save(photo, at: place, look: look, wantsFinished: wantsFinished)
        return place.sidecar
    }

    fileprivate var written: [String] { developer.state.withLock { $0.written } }
}

private func sidecar(_ url: URL) throws -> PhotoSidecar { try PhotoSidecar(jsonData: Data(contentsOf: url)) }

private func names(beside url: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path(percentEncoded: false)).sorted()
}

private func text(_ name: String, beside url: URL) throws -> String {
    try String(decoding: Data(contentsOf: url.deletingLastPathComponent().appending(path: name)), as: UTF8.self)
}

@MainActor @Test func aNewPhotoGetsItsPicture() async throws {
    let bench = Bench(), finisher = finisher(bench), events = Events()
    finisher.start { events.add($0) }
    let photo = try bench.shoot()
    finisher.photoChanged(photo)
    try await eventually { events.count("finished") == 1 }
    #expect(events.all == ["started", "preview", "finished"])
    let made = try #require(try sidecar(photo).finished)
    #expect(made.fileName.hasSuffix("_24mm_LOOK-day.heic") && made.look == day && !made.isHalfSize)
    #expect(try text(made.fileName, beside: photo).hasSuffix("Day full"))
    #expect(try names(beside: photo).count == 3)
    #expect(try text(sidecar(photo).fileName, beside: photo) == "raw")
    try await eventually { !finisher.isBusy.value }
}

@MainActor @Test func photosAreDevelopedInOrder() async throws {
    let bench = Bench(), finisher = finisher(bench), events = Events()
    let old = [try bench.shoot(), try bench.shoot(look: nil)]
    _ = try bench.shoot(wantsFinished: false)
    finisher.start { events.add($0) }
    try await eventually { events.count("finished") == 2 }
    let raws = try old.map { try sidecar($0).fileName }
    #expect(bench.written == ["\(raws[0]) Day full", "\(raws[1]) none full"])
    // Nobody waits for the leftovers, so they get no quick picture.
    #expect(events.count("preview") == 0)
    #expect(try sidecar(old[1]).finished?.fileName.hasSuffix("LOOK-normal.heic") == true)
}

@MainActor @Test func aTakeComesFirst() async throws {
    let bench = Bench(), finisher = finisher(bench), events = Events(), camera = FakeCamera()
    finisher.start { events.add($0) }
    finisher.follow(camera)
    bench.developer.state.withLock { $0.isStuck = true }
    let photo = try bench.shoot()
    finisher.photoChanged(photo)
    try await eventually { bench.written.count == 1 }
    camera.simulate { $0.recording = .recording(seconds: 1, dropped: 0) }
    try await eventually { bench.developer.state.withLock { $0.stops } == 1 }
    bench.developer.state.withLock { $0.isStuck = false }
    try await Task.sleep(for: .milliseconds(100))
    #expect(events.count("finished") == 0 && events.count("failed") == 0)
    #expect(try sidecar(photo).finished == nil)
    #expect(try names(beside: photo).count == 2)
    camera.simulate { $0.recording = .idle }
    try await eventually { events.count("finished") == 1 }
}

@MainActor @Test func nothingIsDevelopedInTheBackground() async throws {
    let bench = Bench(), finisher = finisher(bench), events = Events()
    finisher.sceneChanged(isInFront: false)
    finisher.start { events.add($0) }
    finisher.photoChanged(try bench.shoot())
    try await Task.sleep(for: .milliseconds(100))
    #expect(events.all.isEmpty && finisher.isBusy.value)
    finisher.sceneChanged(isInFront: true)
    try await eventually { events.count("finished") == 1 }
}

@MainActor @Test func thePhoneTestComesFirst() async throws {
    let bench = Bench(), finisher = finisher(bench), events = Events()
    finisher.start { events.add($0) }
    bench.developer.state.withLock { $0.isStuck = true }
    finisher.photoChanged(try bench.shoot())
    try await eventually { bench.written.count == 1 }

    // The photo that is halfway through is given up, and a new one doesn't start.
    finisher.testChanged(isOpen: true)
    try await eventually { bench.developer.state.withLock { $0.stops } == 1 }
    bench.developer.state.withLock { $0.isStuck = false }
    finisher.photoChanged(try bench.shoot())
    try await Task.sleep(for: .milliseconds(100))
    #expect(events.count("finished") == 0 && events.count("failed") == 0)
    #expect(bench.written.count == 1 && finisher.isBusy.value)

    finisher.testChanged(isOpen: false)
    try await eventually { events.count("finished") == 2 }
}

@MainActor @Test func openingTheTestHoldsPhotosAndClosingItLetsThemGo() async throws {
    let model = AppModel(environment: .fake()), finisher = model.photoFinisher
    finisher.start { _ in }
    // It has no details, so it leaves the line as soon as its turn comes.
    let photo = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
    try Data("{}".utf8).write(to: photo)
    model.bench.open(on: model)
    finisher.photoChanged(photo)
    try await Task.sleep(for: .milliseconds(100))
    #expect(finisher.isBusy.value)
    model.bench.close(on: model)
    try await eventually { !finisher.isBusy.value }
}

@MainActor @Test func aNewLookReplacesThePictureOnly() async throws {
    let bench = Bench(), finisher = finisher(bench), events = Events()
    finisher.start { events.add($0) }
    let photo = try bench.shoot()
    let seed = try sidecar(photo).seed
    finisher.photoChanged(photo)
    try await eventually { events.count("finished") == 1 }

    // The look changes twice, the second time while the first is being rendered.
    bench.developer.state.withLock { $0.isStuck = true }
    try bench.files.change(photo) { $0.look = nil }
    finisher.photoChanged(photo)
    try await eventually { bench.written.count == 2 }
    try bench.files.change(photo) { $0.look = night }
    finisher.photoChanged(photo)
    bench.developer.state.withLock { $0.isStuck = false }
    try await eventually { (try? sidecar(photo))?.finished?.look == night }
    try await eventually { !finisher.isBusy.value }
    let now = try sidecar(photo)
    #expect(now.seed == seed && !now.needsFinishing)
    #expect(try names(beside: photo) == [now.fileName, photo.lastPathComponent, now.finished?.fileName].compactMap { $0 }.sorted())
}

@MainActor @Test func rawOnlyAndDeletedPhotosStayAsTheyAre() async throws {
    let bench = Bench(), finisher = finisher(bench), events = Events()
    finisher.start { events.add($0) }
    bench.developer.state.withLock { $0.isStuck = true }
    let raw = try bench.shoot()
    finisher.photoChanged(raw)
    try await eventually { bench.written.count == 1 }
    let gone = try bench.shoot()
    finisher.photoChanged(gone)
    // Both happen without a word to the finisher.
    try bench.files.change(raw) { $0.wantsFinished = false }
    try bench.files.delete(gone)
    bench.developer.state.withLock { $0.isStuck = false }
    try await eventually { !finisher.isBusy.value }
    #expect(events.count("finished") == 0 && events.count("failed") == 0)
    #expect(try names(beside: raw).count == 2)
}

@MainActor @Test func aFailureIsToldOnceAndTheNextPhotoGoesOn() async throws {
    let bench = Bench(), finisher = finisher(bench), events = Events()
    finisher.start { events.add($0) }
    bench.developer.state.withLock { $0.fails = true }
    let photo = try bench.shoot()
    finisher.photoChanged(photo)
    try await eventually { events.count("failed") == 1 }
    bench.developer.state.withLock { $0.fails = false }
    finisher.photoChanged(try bench.shoot())
    try await eventually { events.count("finished") == 1 }
    #expect(try sidecar(photo).needsFinishing)
    #expect(events.count("failed") == 1)
}

@MainActor @Test func littleMemoryMakesASmallPictureFirst() async throws {
    let bench = Bench(), memory = Memory(), finisher = finisher(bench, memory: memory), events = Events()
    memory.bytes.withLock { $0 = 900_000_000 }
    finisher.start { events.add($0) }
    let photo = try bench.shoot()
    finisher.photoChanged(photo)
    try await eventually { events.count("finished") == 1 }
    #expect(try sidecar(photo).finished?.isHalfSize == true)
    try await eventually { !finisher.isBusy.value }

    // Still too little: the small picture stays, and nothing runs in circles.
    finisher.sceneChanged(isInFront: false)
    finisher.sceneChanged(isInFront: true)
    try await eventually { !finisher.isBusy.value }
    #expect(bench.written.count == 1)

    memory.bytes.withLock { $0 = .max }
    finisher.sceneChanged(isInFront: false)
    finisher.sceneChanged(isInFront: true)
    try await eventually { events.count("finished") == 2 }
    #expect(try sidecar(photo).finished?.isHalfSize == false)
    #expect(try names(beside: photo).count == 3)
}

@MainActor @Test func goingBackToTheOldLookIsReportedToo() async throws {
    let bench = Bench(), finisher = finisher(bench), events = Events()
    finisher.start { events.add($0) }
    let photo = try bench.shoot()
    finisher.photoChanged(photo)
    try await eventually { events.count("finished") == 1 }
    bench.developer.state.withLock { $0.isStuck = true }
    try bench.files.change(photo) { $0.look = night }
    finisher.photoChanged(photo)
    try await eventually { events.count("preview") == 2 && bench.written.count == 2 }
    try bench.files.change(photo) { $0.look = day }
    finisher.photoChanged(photo)
    // The viewer shows the preview of the other look, so it has to hear that the old file counts again.
    try await eventually { events.count("finished") == 2 }
    #expect(try sidecar(photo).finished?.look == day)
    #expect(bench.written.count == 2)
}

@MainActor @Test func anEndInTheBackgroundIsNobodysFault() async throws {
    let bench = Bench(), finisher = finisher(bench), events = Events()
    func counts() -> [String: Int]? {
        (try? Data(contentsOf: bench.folders.developingFile())).flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) }
    }
    finisher.start { events.add($0) }
    bench.developer.state.withLock { $0.isStuck = true; $0.ignoresStop = true }
    finisher.photoChanged(try bench.shoot())
    try await eventually { bench.written.count == 1 }
    #expect(counts()?.values.first == 1)
    // Still inside a step that can't be stopped, when iOS puts the app to sleep.
    finisher.sceneChanged(isInFront: false)
    try await eventually { counts()?.isEmpty == true }
    bench.developer.state.withLock { $0.isStuck = false; $0.ignoresStop = false }
    try await Task.sleep(for: .milliseconds(100))
    // What was made in the background isn't trusted.
    #expect(events.count("finished") == 0)
    finisher.sceneChanged(isInFront: true)
    try await eventually { events.count("finished") == 1 }
    #expect(counts()?.isEmpty == true)
}

@MainActor @Test func tooLittleMemoryWaits() async throws {
    let bench = Bench(), memory = Memory(), finisher = finisher(bench, memory: memory), events = Events()
    memory.bytes.withLock { $0 = 300_000_000 }
    finisher.start { events.add($0) }
    finisher.photoChanged(try bench.shoot())
    try await eventually { events.count("failed") == 1 && !finisher.isBusy.value }
    #expect(bench.written.isEmpty)
    memory.bytes.withLock { $0 = .max }
    finisher.sceneChanged(isInFront: false)
    finisher.sceneChanged(isInFront: true)
    try await eventually { events.count("finished") == 1 }
}

@MainActor @Test(arguments: [(1, "half"), (2, "none")]) func aPhotoThatEndedTheAppIsHandledWithCare(endings: Int, size: String) async throws {
    let bench = Bench(), events = Events()
    let photo = try bench.shoot()
    // What the app leaves behind when iOS ends it in the middle of this photo.
    let key = photo.pathComponents.suffix(2).joined(separator: "/")
    try JSONEncoder().encode([key: endings]).write(to: bench.folders.developingFile())
    let part = photo.deletingLastPathComponent().appending(path: ".left.develop")
    try Data().write(to: part)

    let finisher = finisher(bench)
    finisher.start { events.add($0) }
    let next = try bench.shoot()
    finisher.photoChanged(next)
    try await eventually { (try? sidecar(next))?.finished != nil && !finisher.isBusy.value }
    #expect(try sidecar(photo).finished.map { $0.isHalfSize ? "half" : "full" } ?? "none" == size)
    #expect(!FileManager.default.fileExists(atPath: part.path))
    // Without this the viewer would wait for it for ever.
    if size == "none" { try await eventually { events.count("failed") == 1 } }

    // Someone who picks a look gets another full try.
    try bench.files.change(photo) { $0.look = night }
    finisher.photoChanged(photo)
    try await eventually { (try? sidecar(photo))?.finished?.isHalfSize == false }
}

@MainActor @Test func jpegIsAChoice() async throws {
    let bench = Bench(), finisher = finisher(bench), events = Events()
    bench.settings.update { $0.finishedPhotoFormat = .jpeg }
    finisher.start { events.add($0) }
    let photo = try bench.shoot()
    finisher.photoChanged(photo)
    try await eventually { events.count("finished") == 1 }
    #expect(try sidecar(photo).finished?.fileName.hasSuffix("LOOK-day.jpg") == true)
}
