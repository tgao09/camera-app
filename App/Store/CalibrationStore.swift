import CamCore
import Foundation

/// The calibration of one lens with everything it came from. In a file it is a `LensCalibration` with more fields.
struct CalibrationRecord: Codable, Equatable, Sendable {
    var calibration: LensCalibration
    /// An iOS update can change the picture, so the clip points hold for one build.
    var iosBuild: String?
    var points: [ClipPoint] = []
    var variants: [ClipVariant] = []
    /// What the RAW frames said, in plain words.
    var rawCheck: String?

    private enum CodingKeys: String, CodingKey { case iosBuild, points, variants, rawCheck }

    init(calibration: LensCalibration, iosBuild: String? = nil, points: [ClipPoint] = [], variants: [ClipVariant] = [],
         rawCheck: String? = nil) {
        self.calibration = calibration
        self.iosBuild = iosBuild
        self.points = points
        self.variants = variants
        self.rawCheck = rawCheck
    }

    init(from decoder: any Decoder) throws {
        calibration = try LensCalibration(from: decoder)
        let more = try decoder.container(keyedBy: CodingKeys.self)
        iosBuild = try more.decodeIfPresent(String.self, forKey: .iosBuild)
        points = try more.decodeIfPresent([ClipPoint].self, forKey: .points) ?? []
        variants = try more.decodeIfPresent([ClipVariant].self, forKey: .variants) ?? []
        rawCheck = try more.decodeIfPresent(String.self, forKey: .rawCheck)
    }

    func encode(to encoder: any Encoder) throws {
        try calibration.encode(to: encoder)
        var more = encoder.container(keyedBy: CodingKeys.self)
        try more.encodeIfPresent(iosBuild, forKey: .iosBuild)
        try more.encode(points, forKey: .points)
        try more.encode(variants, forKey: .variants)
        try more.encodeIfPresent(rawCheck, forKey: .rawCheck)
    }
}

/// `calibration.json`.
struct CalibrationFile: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version = currentVersion
    var lenses: [CalibrationRecord] = []
    /// The iOS build for which the person was already told to calibrate again.
    var warnedIOSBuild: String?
}

/// Reads and writes `calibration.json`. Writes happen in order on a queue of their own.
final class CalibrationStore: Sendable {
    private let folders: AppFolders
    private let queue = DispatchQueue(label: "procam.calibration", qos: .utility)

    init(folders: AppFolders) { self.folders = folders }

    /// An unreadable file counts as none: the built-in clip points are safe, and a new run takes a minute.
    func load() -> CalibrationFile {
        do {
            let url = try folders.calibrationFile()
            guard FileManager.default.fileExists(atPath: url.path) else { return CalibrationFile() }
            return try JSONDecoder().decode(CalibrationFile.self, from: Data(contentsOf: url))
        } catch {
            Log.error(.calibration, "calibration file unreadable, using the defaults", ["error": "\(error)"])
            return CalibrationFile()
        }
    }

    func save(_ file: CalibrationFile) {
        queue.async { [folders] in
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(file).write(to: folders.calibrationFile(), options: .atomic)
            } catch {
                Log.error(.calibration, "calibration not saved", ["error": "\(error)"])
            }
        }
    }

    /// Returns when every change so far is on disk.
    func flush() async {
        await withCheckedContinuation { done in queue.async { done.resume() } }
    }
}
