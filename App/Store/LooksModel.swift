import CamCore
import Foundation
import Observation

/// All looks, and the active one for video and for photo. WP-22 fills it, then WP-42.
///
/// A moved slider doesn't touch the look itself. It is kept in `changes`, by the ID of the look, until it is saved as a
/// new look or reset. `looks`, `videoLook` and `photoLook` have the changes in them already.
@MainActor @Observable final class LooksModel {
    /// What the look editor asks for. It keeps its look, because the Camera Control can change the active one behind it.
    struct Prompt: Equatable {
        enum Kind { case saveAsNew, rename, delete }
        var kind: Kind
        var look: Look
    }

    /// All of them, without *None*: the looks of the app, then the saved ones, then the imported LUTs.
    /// The bars show only `bar`, and the Film Fridge has the rest.
    private(set) var looks: [Look] = []
    /// Active for video. nil = the normal view. Every change is remembered for the next launch.
    var videoLook: Look? { didSet { if videoLook?.id != oldValue?.id { settings.videoLookID = videoLook?.id } } }
    var photoLook: Look? { didSet { if photoLook?.id != oldValue?.id { settings.photoLookID = photoLook?.id } } }

    /// The looks tony saved, without unsaved changes, by name.
    private(set) var saved: [Look] = []
    /// The imported LUTs.
    private(set) var luts: [LUTRecord] = []
    /// The file whose input is being asked for. The answer goes to `answer(_:input:)`.
    private(set) var question: LUTCandidate?
    /// Shows the file picker.
    var isPickingFiles = false
    /// The question over the look editor.
    var prompt: Prompt?
    /// True while a finger on the picture asks for the normal view.
    var isComparing = false

    /// Moved sliders, by look ID and `LookSlider.rawValue`.
    private var changes: [String: [String: Double]] = [:]
    private struct Drag: Equatable {
        var id: String
        var slider: LookSlider
        var value: Double
    }
    /// Where the finger is. The look may be a moment behind.
    private var drag: Drag?
    @ObservationIgnored private var pause: Task<Void, Never>?
    /// Push and pull makes the film engine prepare again, so a moving finger sends a new value only this often.
    @ObservationIgnored private let pace: Duration

    @ObservationIgnored let swatches: LookSwatches
    @ObservationIgnored private let library: LUTLibrary
    @ObservationIgnored private let store: SavedLooks
    @ObservationIgnored private let settings: SettingsModel
    @ObservationIgnored private let camera: CameraModel
    @ObservationIgnored private let banner: BannerModel
    @ObservationIgnored private let builtIn: [Look]
    /// Films that the engine can't show, so their LUTs stand in. nil = the engine hasn't answered yet, and film looks wait.
    @ObservationIgnored private var missingFilms: Set<FilmParts>?
    /// The IDs of the looks that can be deleted.
    @ObservationIgnored private var ownIDs: Set<String> = []
    @ObservationIgnored private var waiting: [LUTCandidate] = []
    @ObservationIgnored private var isScanning = false

    init(library: LUTLibrary, store: SavedLooks, files: LUTFiles, settings: SettingsModel, camera: CameraModel,
         banner: BannerModel, pace: Duration = .milliseconds(250)) {
        swatches = LookSwatches(files: files)
        self.library = library
        self.store = store
        self.settings = settings
        self.camera = camera
        self.banner = banner
        self.pace = pace
        builtIn = AppLooks.all.filter { look in
            guard case .cube(let file, _) = look.kind, (try? files.url(file)) == nil else { return true }
            Log.error(.looks, "look without its LUT", ["look": look.id])
            return false
        }
        changes = settings.lookChanges
        saved = Self.sorted(store.looksAtLaunch)
        luts = library.recordsAtLaunch
        if settings.lookBar == nil {
            // What was made, imported, changed or used before stays at hand. The rest waits in the fridge.
            let used = [settings.videoLookID, settings.photoLookID].compactMap { $0 }
            settings.lookBar = LookBar(used + changes.keys.sorted() + saved.map(\.id) + luts.map(\.id))
        }
        refresh()
        restoreActive()
        // The film looks follow a moment later, because the engine has to start before it can say which ones it has.
        let films = (builtIn + saved).filter { $0.film != nil }
        Task { [weak self] in
            let usable = Set(await FilmEngine.usable(films).filter { $0.film != nil }.map(\.id))
            self?.engineAnswered(missing: Set(films.filter { !usable.contains($0.id) }.compactMap { $0.film.map(FilmParts.init) }))
            // Last, because nothing else can use the engine until it is done.
            FilmEngine.warmUp()
        }
        if library.wasReset { banner.show("The list of LUTs was damaged. Your LUTs are still here, but check their names and what they expect.") }
        if let problem = store.problem { banner.show(problem) }
    }

    private func engineAnswered(missing: Set<FilmParts>) {
        missingFilms = missing
        refresh()
        restoreActive()
    }

    /// The settings name the looks of the last launch. One that isn't there right now stays in the settings.
    private func restoreActive() {
        if videoLook == nil { videoLook = looks.first { $0.id == settings.videoLookID } }
        if photoLook == nil { photoLook = looks.first { $0.id == settings.photoLookID } }
    }

    // MARK: The bar

    /// The looks tony added, in tony's order.
    var bar: [Look] { (settings.lookBar ?? LookBar()).looks(from: looks) }
    /// The looks that only the fridge has.
    var rest: [Look] { looks.filter { !isInBar($0) } }
    func isInBar(_ look: Look) -> Bool { settings.lookBar?.contains(look.id) ?? false }

    func addToBar(_ look: Look, after other: Look? = nil) { changeBar { $0.add(look.id, after: other?.id) } }
    /// The look itself stays, and so does its use where it is active.
    func removeFromBar(_ look: Look) { changeBar { $0.remove(look.id) } }
    func moveInBar(from offsets: IndexSet, to target: Int) {
        let shown = bar.map(\.id)
        changeBar { $0.move(shown, from: offsets, to: target) }
    }

    private func changeBar(_ change: (inout LookBar) -> Void) {
        var bar = settings.lookBar ?? LookBar()
        change(&bar)
        if settings.lookBar != bar { settings.lookBar = bar }
    }

    /// The bar for something that has the look `own`: a photo or take as it was kept, even if the look was changed or
    /// deleted here since, or the camera. One that isn't in the bar stands in front, so the bar always shows what is on.
    func looks(with own: Look?) -> [Look] {
        guard let own else { return bar }
        return isInBar(own) && bar.contains { $0.id == own.id } ? bar.map { $0.id == own.id ? own : $0 } : [own] + bar
    }

    /// The look as it comes from the strip, with the sliders that were moved for it there.
    func current(_ id: String) -> Look? { looks.first { $0.id == id } }

    // MARK: The active look

    private var isPhoto: Bool { camera.snapshot.mode?.isPhoto ?? false }

    /// The look of the current mode.
    var active: Look? { isPhoto ? photoLook : videoLook }

    /// nil = the normal view.
    func apply(_ look: Look?) {
        // With its moved sliders, also when the caller has the plain one.
        let look = look.flatMap { look in looks.first { $0.id == look.id } ?? look }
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
                    addToBar(record.look)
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
                luts = await library.records
                refresh()
                // Whole packs come from a computer, so those wait in the fridge. The others were picked just now, to be seen.
                if candidate.droppedKey == nil {
                    addToBar(record.look)
                    apply(record.look)
                } else {
                    banner.show("“\(record.name)” is in the Film Fridge.")
                }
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

    // MARK: Sliders

    func isChanged(_ look: Look) -> Bool { !(changes[look.id] ?? [:]).isEmpty }

    /// Where the slider of the active look stands.
    func value(of slider: LookSlider) -> Double {
        if let drag, drag.id == active?.id, drag.slider == slider { return drag.value }
        return active?[slider] ?? 0
    }

    /// Where a double tap puts it.
    func usualValue(of slider: LookSlider) -> Double { active.flatMap { unchanged($0.id) }?[slider] ?? 0 }

    /// While a finger moves a slider. The live picture follows at once, push and pull a few times a second.
    func move(_ slider: LookSlider, to value: Double) {
        guard let id = active?.id, unchanged(id)?[slider] != nil else { return }
        let next = Drag(id: id, slider: slider, value: slider.rounded(value))
        guard next != drag else { return }
        // The finger went on to another slider, or the Camera Control chose another look.
        if let drag, drag.id != id || drag.slider != slider { endMove() }
        drag = next
        if slider == .pushPull { sendPaced() } else { send(next) }
    }

    /// The finger lifted. Sends the last value and saves it.
    func endMove() {
        pause?.cancel()
        pause = nil
        if let drag { send(drag) }
        drag = nil
        saveChanges()
    }

    /// Back to what the look has by itself.
    func reset(_ slider: LookSlider) {
        endMove()
        guard let id = active?.id else { return }
        changes[id]?[slider.rawValue] = nil
        refresh()
        saveChanges()
    }

    func resetAll() {
        endMove()
        guard let id = active?.id else { return }
        forgetChanges(of: id)
    }

    private func sendPaced() {
        guard pause == nil, let drag else { return }
        send(drag)
        pause = Task { [weak self, pace] in
            try? await Task.sleep(for: pace)
            guard !Task.isCancelled, let self else { return }
            self.pause = nil
            if self.drag != drag { self.sendPaced() }
        }
    }

    private func send(_ drag: Drag) {
        let isUsual = unchanged(drag.id)?[drag.slider] == drag.value
        let new = isUsual ? nil : drag.value
        guard changes[drag.id]?[drag.slider.rawValue] != new else { return }
        changes[drag.id, default: [:]][drag.slider.rawValue] = new
        refresh()
    }

    private func forgetChanges(of id: String) {
        changes[id] = nil
        refresh()
        saveChanges()
    }

    private func saveChanges() {
        changes = changes.filter { !$0.value.isEmpty }
        if settings.lookChanges != changes { settings.lookChanges = changes }
    }

    // MARK: Saved looks

    func isSaved(_ look: Look) -> Bool { saved.contains { $0.id == look.id } }
    func record(of look: Look) -> LUTRecord? { luts.first { $0.id == look.id } }
    /// Saved looks and imported LUTs can be renamed and deleted, the looks of the app can't.
    func isOwn(_ look: Look) -> Bool { isSaved(look) || record(of: look) != nil }

    /// What the name field starts with.
    func suggestedName(for look: Look) -> String { SavedLookName.suggestion(for: look.name, taken: looks.map(\.name)) }

    /// Makes a new look from this one with its moved sliders. The old one goes back to how it was.
    func saveAsNew(_ old: Look, name: String) async {
        endMove()
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var new = original(old.id).map(withChanges) else { return }
        new.name = name.isEmpty ? suggestedName(for: old) : name
        do {
            new = try await store.create(new)
            saved = Self.sorted(saved + [new])
            changes[old.id] = nil
            addToBar(new, after: old)
            refresh()
            saveChanges()
            if active?.id == old.id, let shown = looks.first(where: { $0.id == new.id }) { apply(shown) }
        } catch { banner.show(error) }
    }

    /// Writes the moved sliders into a saved look.
    func saveChanges(of look: Look) async {
        endMove()
        guard let old = saved.first(where: { $0.id == look.id }) else { return }
        if await replace(withChanges(old)) { forgetChanges(of: look.id) }
    }

    /// The look with its moved sliders, to be saved.
    private func withChanges(_ look: Look) -> Look {
        let values = changes[look.id] ?? [:]
        var look = look.moved(to: values)
        // A film look that is shown through its LUT has this slider too, and hands the value on to its LUT.
        if let strength = values[LookSlider.strength.rawValue] { look.strength = LookSlider.strength.rounded(strength) }
        return look
    }

    func rename(_ look: Look, to name: String) async {
        if let record = record(of: look) { return await rename(record, to: name) }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, var renamed = saved.first(where: { $0.id == look.id }) else { return }
        renamed.name = name
        await replace(renamed)
    }

    func delete(_ look: Look) async {
        endMove()
        if let record = record(of: look) { return await delete(record) }
        guard isSaved(look) else { return }
        do {
            try await store.delete(look.id)
            saved.removeAll { $0.id == look.id }
            removeFromBar(look)
            forgetChanges(of: look.id)
        } catch { banner.show(error) }
    }

    @discardableResult private func replace(_ look: Look) async -> Bool {
        do {
            try await store.save(look)
            saved = Self.sorted(saved.map { $0.id == look.id ? look : $0 })
            refresh()
            return true
        } catch {
            banner.show(error)
            return false
        }
    }

    private static func sorted(_ looks: [Look]) -> [Look] {
        looks.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    // MARK: Imported LUTs

    func rename(_ record: LUTRecord, to name: String) async { await change { try await $0.rename(record.id, to: name) } }

    /// Saved looks made from this LUT follow.
    func setInput(_ record: LUTRecord, to input: CubeInput) async {
        await change { try await $0.setInput(record.id, to: input) }
    }

    func delete(_ record: LUTRecord) async {
        let users = saved.filter { if case .cube(record.file, _) = $0.kind { true } else { false } }
        guard users.isEmpty else {
            banner.show("“\(record.name)” is still used by \(users.map { "“\($0.name)”" }.joined(separator: ", ")). Delete that first.")
            return
        }
        await change { try await $0.delete(record.id) }
        if !luts.contains(where: { $0.id == record.id }) {
            changeBar { $0.remove(record.id) }
            forgetChanges(of: record.id)
        }
    }

    private func change(_ change: (LUTLibrary) async throws -> Void) async {
        do { try await change(library) } catch { banner.show(error) }
        luts = await library.records
        refresh()
    }

    // MARK: The list

    /// The look as it was made, even if the engine can't show it.
    private func original(_ id: String) -> Look? {
        builtIn.first { $0.id == id } ?? saved.first { $0.id == id } ?? luts.first { $0.id == id }?.look
    }

    /// The look as this phone can show it, without unsaved changes. nil while the film engine starts.
    private func unchanged(_ id: String) -> Look? { original(id).flatMap(usable) }

    private func usable(_ look: Look) -> Look? {
        switch look.kind {
        case .film(let film):
            guard let missingFilms else { return nil }
            return missingFilms.contains(FilmParts(film)) ? FilmEngine.bakedLUT(for: look) : look
        case .cube(let file, _):
            guard let record = luts.first(where: { $0.file == file }) else { return look }
            var look = look
            look.kind = .cube(file: file, input: record.input)
            return look
        }
    }

    /// Makes `looks` again, and keeps the active ones in step with it.
    private func refresh() {
        looks = (builtIn + saved + luts.map(\.look)).compactMap(usable).map { $0.moved(to: changes[$0.id] ?? [:]) }
        let old = ownIDs
        ownIDs = Set(saved.map(\.id) + luts.map(\.id))
        func current(_ look: Look?) -> Look? {
            guard let look else { return nil }
            return looks.first { $0.id == look.id } ?? (old.contains(look.id) ? nil : look)
        }
        if current(videoLook) != videoLook { videoLook = current(videoLook) }
        if current(photoLook) != photoLook { photoLook = current(photoLook) }
    }
}

extension Look {
    var film: FilmSettings? { if case .film(let film) = kind { film } else { nil } }
}

/// The looks that come with the app, from looks.json.
enum AppLooks {
    static let all: [Look] = {
        do {
            guard let url = Bundle.main.url(forResource: "looks", withExtension: "json") else { throw LUTFileMissing() }
            let catalog = try LookCatalog(data: Data(contentsOf: url))
            for dropped in catalog.dropped {
                Log.error(.looks, "look left out", ["look": dropped.id ?? "\(dropped.position)", "reason": dropped.reason])
            }
            return catalog.looks
        } catch {
            Log.error(.looks, "looks.json unusable", ["error": "\(error)"])
            return []
        }
    }()
}
