import CamCore
import CoreGraphics
import Foundation
import Observation

/// One photo on disk.
struct SavedPhoto: Identifiable, Hashable, Sendable {
    let id: URL             // of its sidecar
    var sidecar: PhotoSidecar

    var original: URL { file(sidecar.fileName) }
    var finished: URL? { sidecar.finished.map { file($0.fileName) } }
    var isRAW: Bool { sidecar.mode != .heif48 }

    private func file(_ name: String) -> URL {
        id.deletingLastPathComponent().appending(path: name, directoryHint: .notDirectory)
    }
}

/// Photo mode: takes and saves photos, and holds the last ones for the thumbnail and the viewer.
@MainActor @Observable final class PhotoModel {
    /// A ProRAW file has up to 100 MB, and all of them are in memory until they are saved.
    static let mostInProgress = 3
    /// The library goes back this far. Older ones are in the Files app.
    private static let mostListed = 2000

    /// From the press on the shutter until the file is on disk.
    private(set) var inProgress = 0
    /// Newest first.
    private(set) var photos: [SavedPhoto] = []
    /// Of the last photo.
    private(set) var thumbnail: CGImage?
    /// What the finisher is working on.
    private(set) var finishing: Set<URL> = []
    /// Why a photo has no finished picture, in plain words.
    private(set) var problems: [URL: String] = [:]
    /// The finisher's first picture of a photo, before its file is ready.
    private(set) var preview: (photo: URL, image: CGImage)?
    /// What went wrong in the viewer, which covers the banner.
    var viewerProblem: String?
    /// The photo in the viewer.
    var viewedID: URL?

    @ObservationIgnored let pictures = PhotoPictures()
    @ObservationIgnored private let files: PhotoFiles
    @ObservationIgnored private let folders: AppFolders
    @ObservationIgnored private let camera: CameraModel
    @ObservationIgnored private let looks: LooksModel
    @ObservationIgnored private let settings: SettingsModel
    @ObservationIgnored private let banner: BannerModel
    @ObservationIgnored private let finisher: (any PhotoFinishing)?
    /// Counts the shots, so a slow photo can't put its thumbnail over the one of a later photo.
    @ObservationIgnored private var lastShot = 0
    @ObservationIgnored private var thumbnailShot = 0
    /// Shots whose thumbnail may be on screen although their file isn't in `photos` yet.
    @ObservationIgnored private var unsaved = 0
    /// Grows with every change of `photos`, so that a slow look at the folders can't undo one.
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var hasHintedAtDarkness = false

    init(files: PhotoFiles, folders: AppFolders, camera: CameraModel, looks: LooksModel, settings: SettingsModel,
         banner: BannerModel, finisher: (any PhotoFinishing)? = nil) {
        self.files = files
        self.folders = folders
        self.camera = camera
        self.looks = looks
        self.settings = settings
        self.banner = banner
        self.finisher = finisher
        Task { [weak self] in
            await self?.refresh()
            finisher?.start { [weak self] event in self?.receive(event) }
        }
    }

    // MARK: State

    /// Apple's own HEIF is a finished file, which the app doesn't crop.
    var canBeCropped: Bool { mode != .heif48 }
    private var mode: PhotoMode? { if case .photo(let mode) = camera.snapshot.mode { mode } else { nil } }

    /// Why the shutter is off, in plain words. nil = ready.
    var blockedReason: String? {
        inProgress < Self.mostInProgress ? nil : "\(Self.mostInProgress) photos are still being processed. Wait for one of them."
    }

    /// What the preview shows and the next photo gets. Apple's own HEIF gets none.
    var look: Look? { mode == .heif48 ? nil : looks.photoLook }

    /// Why the looks are off. nil = they work.
    var looksOffReason: String? {
        mode == .heif48 ? "\(PhotoMode.heif48.title) is Apple’s finished picture, so it gets no look. Use a RAW mode for looks." : nil
    }

    /// True while a finished picture of it is on its way.
    func isWaiting(_ photo: SavedPhoto) -> Bool {
        finisher != nil && photo.sidecar.needsFinishing && problems[photo.id] == nil
    }

    var viewed: SavedPhoto? { photos.first { $0.id == viewedID } ?? photos.first }

    // MARK: Modes

    /// Goes to a photo mode, or to the nearest one if the lens turns out not to offer it.
    func apply(_ mode: PhotoMode) async {
        do {
            try await switchCamera(to: mode)
        } catch CameraError.photoNotOffered(_, nearest: let nearest?) {
            do {
                try await switchCamera(to: nearest)
                banner.show("This lens doesn’t offer \(mode.title), so \(nearest.title) is on.")
            } catch { banner.show(error) }
        } catch { banner.show(error) }
    }

    private func switchCamera(to mode: PhotoMode) async throws {
        let stop = camera.snapshot.stop
        try await camera.camera.apply(.photo(mode), layout: nil)
        if mode == .bayer12, stop.zoomFactor != 1 { banner.show(PhotoNotes.leftTheCrop(from: stop, to: stop.lens.baseStop)) }
    }

    private var switchTo12RAW: BannerModel.Action {
        BannerModel.Action(title: "Switch") { [weak self] in
            // The banner may outlive photo mode.
            guard let self, self.mode != nil else { return }
            Task { await self.apply(.bayer12) }
        }
    }

    private var offers12RAW: Bool { camera.snapshot.capabilities?.photoModes.contains(.bayer12) ?? false }

    // MARK: Darkness

    /// True when iOS is likely to change the exposure of a 48 MP photo.
    var isDark: Bool {
        let now = camera.snapshot
        guard now.phase == .running, let mode, mode != .bayer12, offers12RAW,
              let readout = now.readout, let capabilities = now.capabilities else { return false }
        return PhotoNotes.isDark(exposure: now.exposure, readout: readout, isoRange: capabilities.isoRange)
    }

    /// Once until the app is closed. The screen calls it whenever `isDark` changes, and cancels the last call.
    func hintAtDarkness(after patience: Duration = .seconds(1.5)) async {
        guard isDark, !hasHintedAtDarkness else { return }
        // The first readings after a switch mean little, and another message comes first.
        do {
            try await Task.sleep(for: patience)
            while banner.message != nil { try await Task.sleep(for: .milliseconds(300)) }
        } catch { return }
        guard isDark, !hasHintedAtDarkness else { return }
        hasHintedAtDarkness = true
        banner.show(PhotoNotes.darkHint, action: switchTo12RAW)
    }

    // MARK: Taking photos

    /// What the shutter and the volume buttons do in Photo. Returns when the photo is on disk.
    func capture() async {
        guard let mode, inProgress < Self.mostInProgress else { return }
        inProgress += 1
        lastShot += 1
        let shot = lastShot
        let time = BackgroundTime.begin("photo")
        defer {
            inProgress -= 1
            time.end()
        }
        let look = self.look, stop = camera.snapshot.stop, files = self.files, turn = InterfaceSide.turn
        // Apple's own HEIF is finished already.
        let framing = mode == .heif48 ? .none : settings.framingGuides.main
        let wantsFinished = mode != .heif48 && settings.finishesPhotos
        // Beside the exposure, so that looking into the folder doesn't hold up the shutter.
        let reserving = Task.detached(priority: .userInitiated) { try files.reserve(stop) }
        do {
            let photo = try await camera.camera.capturePhoto(mode, turn: turn)
            warnAboutExposure(of: photo)
            let saving = Task.detached(priority: .userInitiated) {
                let place = try await reserving.value
                return SavedPhoto(id: place.sidecar, sidecar: try files.save(photo, at: place, look: look, framing: framing, turn: turn,
                                                                               wantsFinished: wantsFinished))
            }
            let small = await Task.detached(priority: .userInitiated) { PhotoPictures.small(from: photo.fileData) }.value
            unsaved += 1
            show(thumbnail: small, of: shot)
            let result = await saving.result
            unsaved -= 1
            // Without a file, the thumbnail goes back to the last photo that has one.
            if case .failure = result { await remakeThumbnail() }
            let saved = try result.get()
            insert(saved)
            // A later shot may have put an older or a lost photo there.
            if thumbnail == nil || thumbnailShot > shot { await remakeThumbnail() }
            if wantsFinished { finisher?.photoChanged(saved.id) }
        } catch { banner.show(error) }
    }

    /// Before a change of the mode, which has to wait for them. Shorter than the camera's own wait for a lost photo,
    /// so that one can't hold up the switch for long.
    func finishShots(within patience: Duration = .seconds(10)) async {
        let end = ContinuousClock.now + patience
        while inProgress > 0, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private func warnAboutExposure(of photo: CapturedPhoto) {
        guard photo.wasExposureChanged else { return }
        let canSwitch = offers12RAW && photo.mode != .bayer12
        guard let note = PhotoNotes.exposureChanged(requested: photo.requested, taken: photo.info, offers12RAW: canSwitch) else { return }
        banner.show(note, action: canSwitch ? switchTo12RAW : nil)
    }

    private func show(thumbnail image: CGImage?, of shot: Int) {
        guard let image, shot >= thumbnailShot else { return }
        thumbnailShot = shot
        thumbnail = image
    }

    // MARK: The list

    private func insert(_ photo: SavedPhoto) {
        revision += 1
        photos.removeAll { $0.id == photo.id }
        // Two photos can finish in the wrong order.
        let index = photos.firstIndex { Self.isNewer(photo.id, than: $0.id) } ?? photos.endIndex
        photos.insert(photo, at: index)
        // The viewer stays where it is when another photo arrives.
        if viewedID == nil { viewedID = photo.id }
        if photos.count > Self.mostListed { photos.removeLast(photos.count - Self.mostListed) }
    }

    private func replace(_ photo: SavedPhoto) {
        guard let index = photos.firstIndex(where: { $0.id == photo.id }) else { return }
        revision += 1
        photos[index] = photo
    }

    private func forget(_ id: URL) {
        guard let index = photos.firstIndex(where: { $0.id == id }) else { return }
        revision += 1
        // The viewer goes on to the next older photo, or the newer one at the end.
        if viewed?.id == id { viewedID = (photos.dropFirst(index + 1).first ?? photos.prefix(index).last)?.id }
        photos.remove(at: index)
        finishing.remove(id)
        problems[id] = nil
        if preview?.photo == id { preview = nil }
        if index == 0 { Task { await remakeThumbnail() } }
    }

    /// Reads the folders again, because the Files app and Windows can change them at any time.
    func refresh() async {
        let folders = self.folders, most = Self.mostListed
        for _ in 0..<5 {
            let before = revision
            let found = await Task.detached(priority: .utility) { Self.list(folders, most: most) }.value
            guard revision == before else { continue }
            if found != photos {
                let oldNewest = photos.first
                photos = found
                if photos.first != oldNewest || thumbnail == nil { await remakeThumbnail() }
            }
            return
        }
    }

    private nonisolated static func list(_ folders: AppFolders, most: Int) -> [SavedPhoto] {
        guard let root = try? folders.allPhotos() else { return [] }
        func content(_ folder: URL) -> [URL] {
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        }
        var result: [SavedPhoto] = []
        for day in content(root).sorted(by: { $0.lastPathComponent > $1.lastPathComponent }) {
            // Built from the day's name, so that the URLs are the same ones `PhotoFiles` makes.
            let folder = root.appending(path: day.lastPathComponent, directoryHint: .isDirectory)
            let sidecars = content(day).filter { $0.pathExtension == "json" && TakeName(fileName: $0.lastPathComponent)?.series == .photo }
                .map { folder.appending(path: $0.lastPathComponent, directoryHint: .notDirectory) }
                .sorted { isNewer($0, than: $1) }
            for url in sidecars {
                guard let data = try? Data(contentsOf: url), let sidecar = try? PhotoSidecar(jsonData: data) else { continue }
                let photo = SavedPhoto(id: url, sidecar: sidecar)
                guard FileManager.default.fileExists(atPath: photo.original.path(percentEncoded: false)) else { continue }
                result.append(photo)
                if result.count == most { return result }
            }
        }
        return result
    }

    /// By day, then by number. The clock can't tell: tony may travel.
    private nonisolated static func isNewer(_ one: URL, than other: URL) -> Bool {
        let days = [one, other].map { $0.deletingLastPathComponent().lastPathComponent }
        if days[0] != days[1] { return days[0] > days[1] }
        return (TakeName(fileName: one.lastPathComponent)?.number ?? 0) > (TakeName(fileName: other.lastPathComponent)?.number ?? 0)
    }

    private func remakeThumbnail() async {
        // A newer photo that is being written has its own.
        guard unsaved == 0 else { return }
        guard let newest = photos.first else {
            thumbnail = nil
            return
        }
        let shot = lastShot, url = newest.finished ?? newest.original, original = newest.original
        let image = await Task.detached(priority: .utility) {
            PhotoPictures.small(at: url) ?? PhotoPictures.small(at: original)
        }.value
        if unsaved == 0, shot == lastShot, photos.first?.id == newest.id { show(thumbnail: image, of: shot) }
    }

    // MARK: Finished pictures

    private func receive(_ event: PhotoFinishEvent) {
        switch event {
        case .started(let id):
            finishing.insert(id)
            problems[id] = nil
        case .preview(let id, let image):
            // It may have become RAW only in the meantime.
            guard photos.first(where: { $0.id == id })?.sidecar.wantsFinished == true else { return }
            preview = (id, image)
            if photos.first?.id == id, inProgress == 0 { show(thumbnail: image, of: lastShot) }
        case .finished(let id):
            finishing.remove(id)
            problems[id] = nil      // it worked on another try
            Task { await reload(id) }
        case .failed(let id, let text):
            finishing.remove(id)
            problems[id] = text
            banner.show("\(TakeName(fileName: id.lastPathComponent)?.stem ?? "A photo") wasn’t finished. \(text)")
        }
    }

    private func reload(_ id: URL) async {
        let sidecar = await Task.detached(priority: .userInitiated) {
            (try? Data(contentsOf: id)).flatMap { try? PhotoSidecar(jsonData: $0) }
        }.value
        guard let sidecar else { return forget(id) }
        replace(SavedPhoto(id: id, sidecar: sidecar))
        if photos.first?.id == id { await remakeThumbnail() }
    }

    // MARK: The viewer

    /// The finished file has taken its place on the screen.
    func dropPreview(of id: URL) {
        if preview?.photo == id { preview = nil }
    }

    /// Develops the photo again with another look. nil = the normal view. The RAW file stays as it is.
    func setLook(_ look: Look?, of photo: SavedPhoto) async {
        // The same look again is another try after a failure.
        guard photo.isRAW, !photo.sidecar.wantsFinished || photo.sidecar.look != look || problems[photo.id] != nil else { return }
        if await change(photo, { sidecar, _ in
            sidecar.look = look
            sidecar.wantsFinished = true
        }) { finisher?.photoChanged(photo.id) }
    }

    /// Crops the finished picture. The RAW file stays as it is, so every crop can be undone.
    func setFraming(_ framing: FramingGuide, of photo: SavedPhoto) async {
        let framing = framing == .none ? nil : framing
        // The same one again is another try after a failure, as with looks.
        guard photo.isRAW, !photo.sidecar.wantsFinished || photo.sidecar.framing != framing || problems[photo.id] != nil else { return }
        if await change(photo, { sidecar, _ in
            sidecar.framing = framing
            sidecar.wantsFinished = true
        }) { finisher?.photoChanged(photo.id) }
    }

    /// Deletes the finished picture and makes no new one, until a look is picked again.
    func keepRAWOnly(_ photo: SavedPhoto) async {
        guard photo.isRAW, photo.sidecar.wantsFinished else { return }
        guard await change(photo, { sidecar, folder in
            if let name = sidecar.finished?.fileName {
                let file = folder.appending(path: name, directoryHint: .notDirectory)
                do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile {}
            }
            sidecar.wantsFinished = false
            sidecar.finished = nil
        }) else { return }
        finishing.remove(photo.id)
        if photos.first?.id == photo.id { await remakeThumbnail() }
    }

    private func change(_ photo: SavedPhoto, _ body: @escaping @Sendable (inout PhotoSidecar, URL) throws -> Void) async -> Bool {
        let files = self.files, id = photo.id
        if preview?.photo == id { preview = nil }
        problems[id] = nil
        do {
            let new = try await Task.detached(priority: .userInitiated) {
                try files.change(id) { try body(&$0, id.deletingLastPathComponent()) }
            }.value
            replace(SavedPhoto(id: id, sidecar: new))
            return true
        } catch {
            show(viewerError: error)
            return false
        }
    }

    /// The photo and everything made from it.
    func delete(_ photo: SavedPhoto) async {
        let files = self.files
        do {
            try await Task.detached(priority: .userInitiated) { try files.delete(photo.id) }.value
            forget(photo.id)
        } catch {
            show(viewerError: error)
            await refresh()
        }
    }

    private func show(viewerError error: any Error) {
        Log.error(.files, "photo not changed", ["error": "\(error)"])
        viewerProblem = error.localizedDescription
    }
}
