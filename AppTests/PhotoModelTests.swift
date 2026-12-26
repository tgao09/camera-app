import CamCore
import CoreGraphics
import Foundation
import Synchronization
import Testing
import UIKit
@testable import ProCam

/// Notes what it is asked to do, and makes nothing.
private final class FakeFinisher: PhotoFinishing {
    private struct State {
        var asked: [URL] = []
        var report: (@MainActor @Sendable (PhotoFinishEvent) -> Void)?
    }
    private let state = Mutex(State())
    var asked: [URL] { state.withLock { $0.asked } }
    var isStarted: Bool { state.withLock { $0.report != nil } }

    func start(report: @escaping @MainActor @Sendable (PhotoFinishEvent) -> Void) { state.withLock { $0.report = report } }
    func photoChanged(_ sidecar: URL) { state.withLock { $0.asked.append(sidecar) } }
    @MainActor func send(_ event: PhotoFinishEvent) { state.withLock { $0.report }?(event) }
}

/// A door that photos wait behind.
private actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func pass() async {
        if !isOpen { await withCheckedContinuation { waiting.append($0) } }
    }
    /// Until this many wait. Gives up after 10 seconds, and then the test fails at its next check.
    func fill(to count: Int) async throws {
        let end = ContinuousClock.now + .seconds(10)
        while waiting.count < count, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
    }
    /// Lets one through that waits already.
    func letOne() { if !waiting.isEmpty { waiting.removeFirst().resume() } }
    func open() {
        isOpen = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

private let look = Look(id: "test", name: "Test", kind: .cube(file: "bundle:neutral709.cube", input: .appleLog2))

@MainActor private func photoModel(_ mode: PhotoMode = .proRAW48, folders: AppFolders = .temporary()) async throws
    -> (model: AppModel, camera: FakeCamera) {
    let camera = FakeCamera()
    var environment = AppEnvironment.fake(folders: folders)
    environment.camera = camera
    let model = AppModel(environment: environment)
    model.settings.defaultPhotoMode = mode
    // The real finisher can't develop a fake RAW file, and would say so in the banner.
    model.settings.finishesPhotos = false
    model.sceneChanged(to: .active)
    try await eventually { model.camera.snapshot.phase == .running }
    model.screen.show(photo: true)
    try await eventually { model.camera.snapshot.mode == .photo(mode) && model.screen.recordState == .ready && model.camera.isCaptureReady }
    return (model, camera)
}

/// A model of its own beside the one in `model`, because only this one can be given a finisher.
@MainActor private func photos(of model: AppModel, finisher: FakeFinisher) async throws -> PhotoModel {
    let photos = PhotoModel(files: model.photoFiles, folders: model.environment.folders, camera: model.camera, looks: model.looks,
                            settings: model.settings, banner: model.banner, finisher: finisher)
    model.settings.finishesPhotos = true
    try await eventually { finisher.isStarted }
    return photos
}

@MainActor private func setExposure(_ camera: FakeCamera, wasChanged: Bool) async {
    await camera.setPhotoStep { photo in
        CapturedPhoto(fileData: photo.fileData, mode: photo.mode,
                      info: FrameInfo(ptsSeconds: 1, lens: .wide24, iso: 1600, shutterSeconds: 1.0 / 30, aperture: 1.48, infoIsFromFrame: true),
                      requested: ExposureRequest(shutterSeconds: .manual(1.0 / 125), iso: .manual(200)),
                      wasExposureChanged: wasChanged, takenAt: photo.takenAt, stop: photo.stop,
                      whiteBalance: photo.whiteBalance, width: photo.width, height: photo.height)
    }
}

// MARK: Modes

@MainActor @Test func plainRAWLeavesTheCrop() async throws {
    let model = try await photoModel().model
    defer { model.sceneChanged(to: .background) }
    model.screen.select(.mm48)
    try await eventually { model.camera.snapshot.stop == .mm48 }
    await model.photo.apply(.bayer12)
    #expect(model.banner.message?.text == "12 RAW always keeps the whole sensor, so 48 mm is 24 mm now.")
    try await eventually { model.camera.snapshot.mode == .photo(.bayer12) && model.camera.snapshot.stop == .mm24 }
}

@MainActor @Test func theSwitchRemembersThePhotoMode() async throws {
    let model = try await photoModel().model
    defer { model.sceneChanged(to: .background) }
    model.camera.setISO(.manual(400))
    await model.photo.apply(.heif48)
    try await eventually { model.camera.snapshot.mode == .photo(.heif48) }
    model.screen.show(photo: false)
    try await eventually { !model.screen.isPhoto }
    model.screen.show(photo: true)
    try await eventually { model.camera.snapshot.mode == .photo(.heif48) }
    try await eventually { model.camera.snapshot.exposure.iso == .manual(400) }
    try await eventually { model.modeFade.still == nil }
}

@MainActor @Test func appleHEIFGetsNoLook() async throws {
    let model = try await photoModel(.heif48).model
    defer { model.sceneChanged(to: .background) }
    model.looks.photoLook = look
    #expect(model.photo.look == nil && model.photo.looksOffReason != nil && model.previewSettings.look == nil)
    await model.photo.capture()
    let sidecar = try #require(model.photo.photos.first).sidecar
    #expect(sidecar.look == nil && !sidecar.wantsFinished && sidecar.fileName.hasSuffix(".heic"))
    await model.photo.apply(.proRAW48)
    try await eventually { model.previewSettings.look == look }
    #expect(model.photo.looksOffReason == nil)
}

// MARK: Taking photos

@MainActor @Test func aPhotoIsSavedShownAndHandedOn() async throws {
    let model = try await photoModel().model, finisher = FakeFinisher()
    defer { model.sceneChanged(to: .background) }
    let photos = try await photos(of: model, finisher: finisher)
    model.looks.photoLook = look
    await photos.capture()
    let photo = try #require(photos.photos.first)
    #expect(photo.sidecar.look == look && photo.sidecar.needsFinishing && finisher.asked == [photo.id])
    #expect(FileManager.default.fileExists(atPath: photo.original.path(percentEncoded: false)))
    #expect(photos.thumbnail != nil && photos.inProgress == 0 && photos.blockedReason == nil)

    // After a relaunch it is still there, under the same name.
    let later = AppModel(environment: .fake(folders: model.environment.folders))
    try await eventually { later.photo.photos.map(\.id) == [photo.id] && later.photo.thumbnail != nil }
}

/// The app's own model and finisher. A fake photo is no real RAW file, so either answer will do.
@MainActor @Test func theAppHandsPhotosToTheFinisher() async throws {
    let model = try await photoModel().model
    defer { model.sceneChanged(to: .background) }
    model.settings.finishesPhotos = true
    await model.photo.capture()
    let photo = try #require(model.photo.photos.first)
    #expect(model.photo.isWaiting(photo) || model.photo.problems[photo.id] != nil)
    try await eventually(30) { model.photo.problems[photo.id] != nil || model.photo.photos.first?.finished != nil }
}

@MainActor @Test func threePhotosAreTheLimit() async throws {
    let (model, camera) = try await photoModel()
    defer { model.sceneChanged(to: .background) }
    let gate = Gate()
    await camera.setPhotoStep { photo in
        await gate.pass()
        return photo
    }
    for count in 1...3 {
        #expect(model.screen.recordState == .ready)
        model.screen.pressRecord()
        try await eventually { model.photo.inProgress == count }
    }
    let reason = "3 photos are still being processed. Wait for one of them."
    #expect(model.screen.recordState == .blocked(reason))
    model.screen.pressRecord()
    #expect(model.photo.inProgress == 3 && model.banner.message?.text == reason)

    // The three may not have reached the gate yet, so it is asked until one is through.
    let end = ContinuousClock.now + .seconds(10)
    while model.photo.inProgress == 3, ContinuousClock.now < end {
        await gate.letOne()
        try await Task.sleep(for: .milliseconds(50))
    }
    #expect(model.screen.recordState == .ready)
    await gate.open()
    try await eventually { model.photo.inProgress == 0 }
    #expect(model.photo.photos.compactMap { TakeName(fileName: $0.sidecar.fileName)?.number } == [3, 2, 1])
}

@MainActor @Test func aLostPhotoFreesItsPlace() async throws {
    let (model, camera) = try await photoModel()
    defer { model.sceneChanged(to: .background) }
    await camera.setPhotoStep { _ in throw CameraError.photoLost }
    await model.photo.capture()
    #expect(model.banner.message?.text == CameraError.photoLost.errorDescription)
    #expect(model.photo.inProgress == 0 && model.photo.photos.isEmpty)
}

@MainActor @Test func anOlderPictureDoesNotHideTheNextPhoto() async throws {
    let (model, camera) = try await photoModel(), finisher = FakeFinisher()
    defer { model.sceneChanged(to: .background) }
    let photos = try await photos(of: model, finisher: finisher)
    await photos.capture()
    let first = try #require(photos.photos.first), taken = photos.thumbnail
    let gate = Gate()
    await camera.setPhotoStep { photo in
        await gate.pass()
        return photo
    }
    for count in 1...2 {
        Task { await photos.capture() }
        try await gate.fill(to: count)
    }
    // The first photo gets its finished picture while two more are in the camera.
    finisher.send(.finished(first.id))
    try await eventually { photos.thumbnail !== taken }
    let older = photos.thumbnail
    await gate.letOne()
    try await eventually { photos.inProgress == 1 }
    #expect(photos.photos.count == 2 && photos.thumbnail !== older)
    await gate.open()
    try await eventually { photos.inProgress == 0 }
}

@MainActor @Test func aChangedExposureOffers12RAW() async throws {
    let (model, camera) = try await photoModel()
    defer { model.sceneChanged(to: .background) }
    await setExposure(camera, wasChanged: false)
    await model.photo.capture()
    #expect(model.banner.message == nil)

    await setExposure(camera, wasChanged: true)
    await model.photo.capture()
    let message = try #require(model.banner.message)
    #expect(message.text == "iOS changed your shutter to 1/30 and ISO to 1600. Use 12 RAW to keep your values.")
    let sidecar = try #require(model.photo.photos.first).sidecar
    #expect(sidecar.wasExposureChanged && sidecar.requested.iso == .manual(200) && sidecar.frame.iso == 1600)
    #expect(message.action?.title == "Switch")
    message.action?.run()
    try await eventually { model.camera.snapshot.mode == .photo(.bayer12) }
}

@MainActor @Test func darknessIsMentionedOnce() async throws {
    let (model, camera) = try await photoModel()
    defer { model.sceneChanged(to: .background) }
    await model.photo.hintAtDarkness(after: .zero)
    #expect(model.banner.message == nil)
    camera.simulate { $0.readout?.iso = 5280 }
    try await eventually { model.photo.isDark }
    await model.photo.hintAtDarkness(after: .zero)
    #expect(model.banner.message?.text == PhotoNotes.darkHint)
    model.banner.dismiss()
    await model.photo.hintAtDarkness(after: .zero)
    #expect(model.banner.message == nil)
}

@MainActor @Test func theSwitchWaitsForAPhotoInProgress() async throws {
    let (model, camera) = try await photoModel()
    defer { model.sceneChanged(to: .background) }
    let gate = Gate()
    await camera.setPhotoStep { photo in
        await gate.pass()
        return photo
    }
    model.screen.pressRecord()
    try await eventually { model.photo.inProgress == 1 }
    model.screen.show(photo: false)
    #expect(model.screen.recordState == .busy)
    try await eventually { model.banner.message != nil }
    try await Task.sleep(for: .milliseconds(100))
    #expect(model.screen.isPhoto && model.modeFade.still == nil)
    await gate.open()
    try await eventually { !model.screen.isPhoto && model.screen.recordState != .busy }
    #expect(model.photo.photos.count == 1)
}

// MARK: The viewer

@MainActor @Test func theViewerStaysOnItsPhoto() async throws {
    let model = try await photoModel().model
    defer { model.sceneChanged(to: .background) }
    await model.photo.capture()
    model.screen.openPhotos()
    let first = try #require(model.photo.viewed)
    await model.photo.capture()
    #expect(model.photo.photos.count == 2 && model.photo.viewed == first)
    model.screen.openPhotos()
    #expect(model.photo.viewed == model.photo.photos.first && model.photo.viewed != first)
}

@MainActor @Test func aFailedPhotoCanBeTriedAgain() async throws {
    let model = try await photoModel().model, finisher = FakeFinisher()
    defer { model.sceneChanged(to: .background) }
    let photos = try await photos(of: model, finisher: finisher)
    await photos.capture()
    let photo = try #require(photos.photos.first)
    #expect(photos.isWaiting(photo))
    await photos.setLook(photo.sidecar.look, of: photo)
    #expect(finisher.asked.count == 1)
    finisher.send(.failed(photo.id, "Memory was short."))
    #expect(!photos.isWaiting(photo) && photos.problems[photo.id] == "Memory was short.")
    await photos.setLook(photo.sidecar.look, of: photo)
    #expect(finisher.asked.count == 2 && photos.isWaiting(photo))
}

@MainActor @Test func aPhotoGetsAnotherLookOrNone() async throws {
    let model = try await photoModel().model, finisher = FakeFinisher()
    defer { model.sceneChanged(to: .background) }
    let photos = try await photos(of: model, finisher: finisher)
    await photos.capture()
    let taken = try #require(photos.photos.first)
    finisher.send(.started(taken.id))
    #expect(photos.finishing == [taken.id])

    // As the finisher does it.
    let picture = taken.id.deletingLastPathComponent().appending(path: "P0001_LOOK.heic", directoryHint: .notDirectory)
    try Data("picture".utf8).write(to: picture)
    try model.photoFiles.change(taken.id) {
        $0.finished = .init(fileName: picture.lastPathComponent, look: $0.look, madeAt: $0.takenAt, seconds: 1)
    }
    finisher.send(.finished(taken.id))
    try await eventually { photos.photos.first?.finished == picture }
    #expect(photos.finishing.isEmpty)

    await photos.setLook(look, of: try #require(photos.photos.first))
    #expect(photos.photos.first?.sidecar.look == look && photos.photos.first?.sidecar.needsFinishing == true)
    #expect(finisher.asked == [taken.id, taken.id])

    await photos.keepRAWOnly(try #require(photos.photos.first))
    let kept = try #require(photos.photos.first)
    #expect(!kept.sidecar.wantsFinished && kept.finished == nil)
    #expect(!FileManager.default.fileExists(atPath: picture.path(percentEncoded: false)))
    #expect(FileManager.default.fileExists(atPath: kept.original.path(percentEncoded: false)))
    #expect(try PhotoSidecar(jsonData: Data(contentsOf: kept.id)) == kept.sidecar)
}

@MainActor @Test func deletingTakesEverythingOfOnePhoto() async throws {
    let model = try await photoModel().model
    defer { model.sceneChanged(to: .background) }
    await model.photo.capture()
    await model.photo.capture()
    let photos = model.photo.photos
    #expect(photos.count == 2)
    let folder = photos[0].id.deletingLastPathComponent()
    let name = try #require(TakeName(fileName: photos[0].sidecar.fileName))
    try Data("picture".utf8).write(to: folder.appending(path: name.finished(lookID: "test", existing: [String]())))
    await model.photo.delete(photos[0])
    #expect(model.photo.photos == [photos[1]] && model.photo.viewed == photos[1] && model.photo.viewerProblem == nil)
    let left = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
    #expect(left == [photos[1].original, photos[1].id].map(\.lastPathComponent).sorted())
    // The finisher may still hold it.
    #expect(throws: (any Error).self) { try model.photoFiles.change(photos[0].id) { $0.look = nil } }
    #expect(!FileManager.default.fileExists(atPath: photos[0].id.path(percentEncoded: false)))
}

// MARK: Screenshots

/// Called by `screenshotsOfTheMainScreen`, so that only one window is on screen at a time.
@MainActor func takeScreenshotsOfPhotoMode() async throws {
    let (model, camera) = try await photoModel()
    defer { model.sceneChanged(to: .background) }
    await setExposure(camera, wasChanged: true)
    await model.photo.capture()
    try await screenshot(model, "photo-exposure-changed")
    model.banner.dismiss()
    await model.photo.apply(.heif48)
    try await eventually { model.photo.looksOffReason != nil }
    try await screenshot(model, "photo-heif")
    model.screen.openPhotos()
    try await screenshot(model, "photo-viewer")
}
