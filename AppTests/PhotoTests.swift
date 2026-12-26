import CamCore
import Foundation
import Testing
@testable import ProCam

private func photo(_ mode: PhotoMode = .proRAW48, data: Data = Data("photo".utf8)) -> CapturedPhoto {
    CapturedPhoto(fileData: data, mode: mode,
                  info: FrameInfo(ptsSeconds: 1, lens: .wide24, iso: 200, shutterSeconds: 1.0 / 60, aperture: 1.48, infoIsFromFrame: true),
                  requested: ExposureRequest(), wasExposureChanged: false, takenAt: .now, stop: .mm24,
                  whiteBalance: .init(request: .auto, kelvin: 5600, tint: 0), width: 8064, height: 6048)
}

private func processor(ended: @escaping @Sendable () -> Void = {}) -> PhotoProcessor {
    PhotoProcessor(.init(mode: .proRAW48, stop: .mm24, requested: ExposureRequest(), readout: nil, whiteBalance: .auto, takenAt: .now),
                   ended: ended)
}

// MARK: One answer for each photo

@Test func aLostPhotoAnswersOnce() async throws {
    try await confirmation(expectedCount: 1) { ended in
        let shot = processor { ended() }
        let waiting = Task { try await shot.photo() }
        // Before or after the caller waits, both must work.
        shot.giveUp(CameraError.photoLost)
        shot.giveUp(CameraError.photoFailed)
        let result = try await within { await waiting.result }
        #expect(throws: CameraError.photoLost) { try result.get() }
    }
}

@Test func aPhotoThatEndedBeforeAnyoneWaitedStillAnswers() async throws {
    let shot = processor()
    shot.giveUp(CameraError.photoLost)
    await #expect(throws: CameraError.photoLost) { try await within { try await shot.photo() } }
}

// MARK: Files

@Test func quickShotsGetTheirOwnNames() throws {
    let files = PhotoFiles(folders: .temporary())
    let first = try files.reserve(.mm24), second = try files.reserve(.mm24)
    #expect(first.name.number == 1 && second.name.number == 2)

    // The second is ready first.
    try files.save(photo(.bayer12), at: second, look: nil, wantsFinished: false)
    try files.save(photo(), at: first, look: nil, wantsFinished: true)
    let names = try FileManager.default.contentsOfDirectory(atPath: first.folder.path(percentEncoded: false)).sorted()
    #expect(names == [first.photo(.proRAW48), first.sidecar, second.photo(.bayer12), second.sidecar].map(\.lastPathComponent).sorted())
    let sidecar = try PhotoSidecar(jsonData: Data(contentsOf: first.sidecar))
    #expect(sidecar.fileName == first.photo(.proRAW48).lastPathComponent && sidecar.needsFinishing)
    #expect(try Data(contentsOf: first.photo(.proRAW48)) == Data("photo".utf8))
}

@Test func namesGoOnAfterARestart() throws {
    let folders = AppFolders.temporary()
    let files = PhotoFiles(folders: folders)
    try files.save(photo(), at: files.reserve(.mm24), look: nil, wantsFinished: true)
    #expect(try PhotoFiles(folders: folders).reserve(.mm100).name.number == 2)
}

@Test func aPhotoNeverReplacesAnother() throws {
    let files = PhotoFiles(folders: .temporary())
    let place = try files.reserve(.mm24)
    try files.save(photo(), at: place, look: nil, wantsFinished: true)
    #expect(throws: (any Error).self) { try files.save(photo(data: Data("other".utf8)), at: place, look: nil, wantsFinished: true) }
    #expect(try Data(contentsOf: place.photo(.proRAW48)) == Data("photo".utf8))
    let names = try FileManager.default.contentsOfDirectory(atPath: place.folder.path(percentEncoded: false))
    #expect(names.count == 2)
}

// MARK: The shutter button

@MainActor @Test func theShutterFollowsTheReadiness() async throws {
    let camera = FakeCamera()
    var environment = AppEnvironment.fake()
    environment.camera = camera
    let model = AppModel(environment: environment)
    model.sceneChanged(to: .active)
    defer { model.sceneChanged(to: .background) }
    try await eventually { model.camera.snapshot.phase == .running }
    #expect(!model.camera.isCaptureReady)
    model.screen.show(photo: true)
    try await eventually { model.camera.isCaptureReady }
    camera.simulate { $0.photoReadiness = .pausing }
    try await eventually { !model.camera.isCaptureReady }
    try await eventually { model.screen.recordState == .ready }
    camera.simulate { $0.photoReadiness = .busy }
    try await eventually { model.screen.recordState == .busy }
}
