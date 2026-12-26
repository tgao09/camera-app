import CamCore
import Foundation
import Observation

/// All looks, and the active one for video and for photo. WP-22 fills it, then WP-42.
@MainActor @Observable final class LooksModel {
    /// What the strip shows, without *None*: the looks of the app, then the imported LUTs.
    private(set) var looks: [Look] = []
    /// Active for video. nil = the normal view. Every change is remembered for the next launch.
    var videoLook: Look? { didSet { if videoLook?.id != oldValue?.id { settings.videoLookID = videoLook?.id } } }
    var photoLook: Look? { didSet { if photoLook?.id != oldValue?.id { settings.photoLookID = photoLook?.id } } }

    /// The imported LUTs. Only these can be renamed, changed or deleted.
    private(set) var luts: [LUTRecord] = []
    /// The file whose input is being asked for. The answer goes to `answer(_:input:)`.
    private(set) var question: LUTCandidate?
    /// Shows the file picker.
    var isPickingFiles = false
    /// The LUT whose name, input and delete button take the place of the strip.
    var editedID: String?

    @ObservationIgnored private let library: LUTLibrary
    @ObservationIgnored private let settings: SettingsModel
    @ObservationIgnored private let camera: CameraModel
    @ObservationIgnored private let banner: BannerModel
    @ObservationIgnored private var builtIn: [Look] = []
    @ObservationIgnored private var waiting: [LUTCandidate] = []
    @ObservationIgnored private var isScanning = false

    init(library: LUTLibrary, files: LUTFiles, settings: SettingsModel, camera: CameraModel, banner: BannerModel) {
        self.library = library
        self.settings = settings
        self.camera = camera
        self.banner = banner
        show(library.recordsAtLaunch)
        let builtIn = Self.builtInLooks(files: files)
        // The film looks follow a moment later, because the engine has to start before it can say which ones it has.
        show(builtIn: builtIn.filter { if case .film = $0.kind { false } else { true } })
        Task { [weak self] in
            let usable = await FilmEngine.usable(builtIn)
            self?.show(builtIn: usable)
            // Last, because nothing else can use the engine until it is done.
            FilmEngine.warmUp()
        }
        if library.wasReset { banner.show("The list of LUTs was damaged. Your LUTs are still here, but check their names and what they expect.") }
    }

    // MARK: The active look

    private var isPhoto: Bool { camera.snapshot.mode?.isPhoto ?? false }

    /// The look of the current mode.
    var active: Look? { isPhoto ? photoLook : videoLook }

    /// nil = the normal view.
    func apply(_ look: Look?) {
        if isPhoto {
            photoLook = look
            settings.photoLookID = look?.id
        } else {
            videoLook = look
            settings.videoLookID = look?.id     // also forgets a saved look that isn't there any more
        }
    }

    // MARK: Import

    /// Files from the picker or from "Open in ProCam".
    func importFiles(_ urls: [URL]) async {
        for url in urls {
            do {
                switch try await library.read(url) {
                case .new(let candidate): enqueue(candidate)
                case .known(let record):
                    apply(record.look)
                    banner.show("This LUT is already here, as “\(record.name)”.")
                }
            } catch { banner.show(error) }
        }
    }

    /// Looks for files that were put into Documents/LUTs from a computer. Runs when the app comes to the front.
    func findDroppedFiles() async {
        guard !isScanning else { return }
        isScanning = true
        defer { isScanning = false }
        do {
            let found = try await library.scanDropped()
            found.candidates.forEach(enqueue)
            if let first = found.errors.first {
                let others = found.errors.count - 1
                banner.show(others == 0 ? first.localizedDescription
                    : "\(first.localizedDescription) \(others) more can't be used either.")
            }
        } catch { banner.show(error) }
    }

    /// `input` nil: don't import it.
    func answer(_ candidate: LUTCandidate, input: CubeInput?) async {
        question = nil
        waiting.removeAll { $0.id == candidate.id }
        do {
            if let input {
                let record = try await library.add(candidate, input: input)
                show(await library.records)
                // One from a computer waits in the strip. The others were picked just now, to be seen.
                if candidate.droppedKey == nil { apply(record.look) }
            } else {
                try await library.decline(candidate)
            }
        } catch { banner.show(error) }
        askNext()
    }

    private func enqueue(_ candidate: LUTCandidate) {
        if !waiting.contains(where: { $0.id == candidate.id }) { waiting.append(candidate) }
        askNext()
    }

    private func askNext() {
        if question == nil { question = waiting.first }
    }

    // MARK: Changes

    var edited: LUTRecord? { luts.first { $0.id == editedID } }

    /// Also applies it, so its input can be judged on the picture.
    func edit(_ look: Look) {
        guard luts.contains(where: { $0.id == look.id }) else {
            banner.show("Looks that come with the app can't be changed.")
            return
        }
        apply(look)
        editedID = look.id
    }

    func rename(_ record: LUTRecord, to name: String) async { await change { try await $0.rename(record.id, to: name) } }

    func setInput(_ record: LUTRecord, to input: CubeInput) async {
        await change { try await $0.setInput(record.id, to: input) }
    }

    func delete(_ record: LUTRecord) async {
        await change { try await $0.delete(record.id) }
        if edited == nil { editedID = nil }
    }

    private func change(_ change: (LUTLibrary) async throws -> Void) async {
        do { try await change(library) } catch { banner.show(error) }
        show(await library.records)
    }

    /// Takes over the looks of the app. May run again later, with a list that took longer to make.
    private func show(builtIn: [Look]) {
        self.builtIn = builtIn
        show(luts)
        // The settings name the looks of the last launch. One that isn't there right now stays in the settings.
        if videoLook == nil { videoLook = looks.first { $0.id == settings.videoLookID } }
        if photoLook == nil { photoLook = looks.first { $0.id == settings.photoLookID } }
    }

    /// Takes over the list of LUTs, and keeps the active looks in step with it.
    private func show(_ records: [LUTRecord]) {
        let old = Set(luts.map(\.id))
        luts = records
        looks = builtIn + records.map(\.look)
        func current(_ look: Look?) -> Look? {
            guard let look else { return nil }
            return looks.first { $0.id == look.id } ?? (old.contains(look.id) ? nil : look)
        }
        if current(videoLook) != videoLook { videoLook = current(videoLook) }
        if current(photoLook) != photoLook { photoLook = current(photoLook) }
    }

    private static func builtInLooks(files: LUTFiles) -> [Look] {
        do {
            guard let url = Bundle.main.url(forResource: "looks", withExtension: "json") else { throw LUTFileMissing() }
            let catalog = try LookCatalog(data: Data(contentsOf: url))
            for dropped in catalog.dropped {
                Log.error(.looks, "look left out", ["look": dropped.id ?? "\(dropped.position)", "reason": dropped.reason])
            }
            return catalog.looks.filter { look in
                switch look.kind {
                case .film: return true
                case .cube(let file, _):
                    if (try? files.url(file)) != nil { return true }
                    Log.error(.looks, "look without its LUT", ["look": look.id])
                    return false
                }
            }
        } catch {
            Log.error(.looks, "looks.json unusable", ["error": "\(error)"])
            return []
        }
    }
}
