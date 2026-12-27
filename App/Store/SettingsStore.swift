import CamCore
import Foundation

enum FinishedPhotoFormat: String, Codable, CaseIterable, Sendable { case heic, jpeg }

/// What a capture layout did on this phone, for one mode and one iOS build.
struct LayoutRecord: Codable, Hashable, Sendable {
    var mode: String            // `VideoMode.settingsKey`
    var layout: CaptureLayout
    var iosBuild: String
    var works: Bool
}

/// Everything that survives a relaunch, except calibrations, looks and the finishing queue, which have their own files.
/// To add a setting, add a `var` with a default here. An older file without it then still loads.
/// That works for this struct only: a type used inside it must handle its own missing fields.
struct AppSettings: Codable, Hashable, Sendable {
    static let currentVersion = 2

    var version = currentVersion
    var defaultVideoSource = VideoMode.Source.log2
    /// The last ProRes or HEVC chosen for Apple's Log 2. nil = ProRes 422 LT.
    var defaultVideoCodec: VideoCodec?
    var defaultFrameRate = FrameRate.fps24
    var defaultPhotoMode = PhotoMode.proRAW48
    var recordsSound = true
    /// Apple's stabilization while recording. Off: it crops, and it hides what the lens really sees.
    var steadiness = Steadiness.off
    /// The person's choice. Where a take really goes also depends on the codec and on the drive being there.
    var recordPlace = RecordPlace.fast
    /// Off, because most Log takes are graded elsewhere, and the look is only for the preview.
    var makesFinishedCopies = false
    var finishPreset = FinishPreset.share
    /// Crops finished copies to the framing guide of their take.
    var cropsFinishedCopies = false
    /// The iOS build that couldn't read a ProRes RAW take. Another one gets a new try.
    var rawUnreadableIOSBuild: String?
    var finishesPhotos = false          // RAW photos also get a finished picture, with the look. Off: only when a look is picked
    var finishedPhotoFormat = FinishedPhotoFormat.heic
    var videoLookID: String?            // nil = the normal view
    var photoLookID: String?
    /// Moved sliders that weren't saved as a look, by look ID and `LookSlider.rawValue`.
    var lookChanges: [String: [String: Double]] = [:]
    var showsZebras = true
    var showsFalseColour = false
    var showsHistogram = false
    var showsGrid = false
    /// At most two. The first one is noted in the take, see `framingGuides.main`.
    var framingGuides: [FramingGuide] = []
    /// How much the anamorphic lens on the phone squeezes the picture. 1 = there is none.
    var desqueeze = 1.0
    /// What RAW means for the editor and the lenses is explained once.
    var hasReadRAWNotes = false
    /// So is a look in the file.
    var hasReadBakedLookNote = false
    /// Bench check 14 turns this off when the film engine is too slow. Film looks then use their LUTs in the preview.
    var usesFilmEngineLive = true
    var layouts: [LayoutRecord] = []
    /// Measured on finished takes, keyed by `VideoMode.settingsKey`.
    var bytesPerSecond: [String: Double] = [:]
    /// The iOS build the test bench last ran on. nil = never.
    var benchIOSBuild: String?
    /// What the test bench said about our own Log. nil = nothing yet.
    var ownLog: OwnLogRecord?

    /// Layouts that failed or worked with this mode on this iOS build.
    func layouts(for mode: VideoMode, iosBuild: String, thatWork works: Bool) -> Set<CaptureLayout> {
        Set(layouts.filter { $0.mode == mode.settingsKey && $0.iosBuild == iosBuild && $0.works == works }.map(\.layout))
    }

    /// Results from another iOS build are dropped, because an update can fix or break a layout.
    mutating func remember(_ layout: CaptureLayout, for mode: VideoMode, iosBuild: String, works: Bool) {
        let key = mode.settingsKey
        layouts.removeAll { $0.iosBuild != iosBuild || ($0.mode == key && $0.layout == layout) }
        layouts.append(LayoutRecord(mode: key, layout: layout, iosBuild: iosBuild, works: works))
    }
}

extension VideoMode {
    /// Names this mode in the settings file: "log2-3840x2160-24:1-proRes422HQ".
    var settingsKey: String {
        "\(source.rawValue)-\(width)x\(height)-\(rate.frames):\(rate.seconds)-\(codec.rawValue)"
    }
}

/// The settings, readable and changeable from any queue. The screens use `SettingsModel` instead.
final class SettingsStore: Sendable {
    /// The file couldn't be read, so everything is back to its default.
    let wasReset: Bool
    private let current: Broadcaster<AppSettings>
    private let folders: AppFolders
    private let queue = DispatchQueue(label: "procam.settings", qos: .utility)

    init(folders: AppFolders) {
        self.folders = folders
        let loaded = Self.load(folders)
        current = Broadcaster(loaded ?? AppSettings())
        wasReset = loaded == nil
    }

    var value: AppSettings { current.value }

    /// The latest settings at once, then every change.
    func stream() -> AsyncStream<AppSettings> { current.stream() }

    /// Changes the settings in one step, so two queues can't undo each other's change, and saves them.
    @discardableResult
    func update(_ change: (inout AppSettings) -> Void) -> AppSettings {
        let new = current.update {
            change(&$0)
            // JSON has no infinity, and one bad measurement must not keep the rest from being saved.
            $0.bytesPerSecond = $0.bytesPerSecond.filter { $0.value.isFinite }
        }
        queue.async { self.save() }
        return new
    }

    /// Returns when every change so far is on disk.
    func flush() async {
        await withCheckedContinuation { done in queue.async { done.resume() } }
    }

    /// Blocks the caller. Only for the last moment before the app ends.
    func flushNow() { queue.sync {} }

    /// On `queue`, and always with the newest value, so the last write wins.
    private func save() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(value).write(to: folders.settingsFile(), options: .atomic)
        } catch {
            Log.error(.settings, "settings not saved", ["error": "\(error)"])
        }
    }

    /// nil = there is a file, but it can't be used. It is kept under another name for the report.
    private static func load(_ folders: AppFolders) -> AppSettings? {
        do {
            let file = try folders.settingsFile()
            guard FileManager.default.fileExists(atPath: file.path) else { return AppSettings() }
            do {
                return try decode(Data(contentsOf: file))
            } catch {
                Log.error(.settings, "settings file unreadable, using defaults", ["error": "\(error)"])
                let broken = try folders.brokenSettingsFile()
                if FileManager.default.fileExists(atPath: broken.path) { try FileManager.default.removeItem(at: broken) }
                try FileManager.default.moveItem(at: file, to: broken)
                return nil
            }
        } catch {
            Log.error(.settings, "settings folder unusable", ["error": "\(error)"])
            return nil
        }
    }

    /// Lays the file's values over the defaults, so a setting that is newer than the file gets its default.
    static func decode(_ data: Data) throws -> AppSettings {
        struct NotAnObject: Error {}
        guard let saved = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let defaults = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AppSettings())) as? [String: Any]
        else { throw NotAnObject() }
        let merged = defaults.merging(saved) { _, saved in saved }
        var settings = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: merged))
        // Version 2 follows tony's way of working: clean Log and ProRAW, looks for the preview, exports by hand, and
        // no anamorphic lens. The old defaults are in his file, so they are changed once.
        if settings.version < 2 {
            settings.makesFinishedCopies = false
            settings.finishesPhotos = false
            settings.desqueeze = 1
            settings.framingGuides.removeAll { !FramingGuide.choices.contains($0) }     // 4:5 has no switch any more
        }
        settings.version = AppSettings.currentVersion
        return settings
    }
}
