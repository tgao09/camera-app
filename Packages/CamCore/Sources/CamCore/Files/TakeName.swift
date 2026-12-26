import Foundation

/// The last part of a clean take's file name.
public enum TakeKind: String, Codable, CaseIterable, Sendable {
    case log2 = "LOG2", openGate = "OG", raw = "RAW", ownLog = "OWNLOG", baked = "BAKED"

    public init(_ source: VideoMode.Source, bakesLook: Bool = false) {
        if bakesLook { self = .baked; return }
        self = switch source {
        case .log2: .log2
        case .log2OpenGate: .openGate
        case .rawOpenGate: .raw
        case .ownLogOpenGate: .ownLog
        }
    }
}

/// Names every file of one take or photo: `A001_1530_24mm` or `P0001_1530_24mm`, plus an ending.
public struct TakeName: Hashable, Sendable {
    public enum Series: String, Codable, Sendable { case video, photo }

    public var series: Series
    /// Counts from 1 in each day's folder. For video, 1000 is B001.
    public var number: Int
    public var hour: Int
    public var minute: Int
    public var stop: FocalStop

    public init(series: Series, number: Int, hour: Int, minute: Int, stop: FocalStop) {
        self.series = series
        self.number = number
        self.hour = hour
        self.minute = minute
        self.stop = stop
    }

    /// The next free name in a day's folder. `fileNames` is everything in it: sidecars and finished copies count
    /// too, so a number isn't used again after its clean take was deleted. A file that isn't written yet doesn't
    /// count: create the sidecar or keep the number before asking for the next name.
    public static func next(_ series: Series, in fileNames: some Sequence<String>, at date: Date, stop: FocalStop,
                            calendar: Calendar = .current) -> TakeName {
        let highest = fileNames.lazy.compactMap { TakeName(fileName: $0) }
            .filter { $0.series == series }.map(\.number).max() ?? 0
        return TakeName(series: series, number: highest + 1, hour: calendar.component(.hour, from: date),
                        minute: calendar.component(.minute, from: date), stop: stop)
    }

    /// Reads the name back from any file of the take. Text that tony added after the focal length is ignored.
    public init?(fileName: String) {
        let pattern = /([A-Z])([0-9]{3,})_([0-9]{2})([0-9]{2})_([0-9]+)mm(?![0-9A-Za-z])/
        guard let match = fileName.prefixMatch(of: pattern)?.output,
              let digits = Int(match.2), digits > 0, digits < 1_000_000,
              let hour = Int(match.3), hour < 24, let minute = Int(match.4), minute < 60,
              let millimetres = Int(match.5), let stop = FocalStop(rawValue: millimetres),
              let roll = Self.rolls.firstIndex(of: Character(String(match.1)))
        else { return nil }
        if match.1 == "P", match.2.count > 3 {
            self.init(series: .photo, number: digits, hour: hour, minute: minute, stop: stop)
        } else if match.2.count == 3 || roll == Self.rolls.count - 1 {
            self.init(series: .video, number: roll * Self.takesPerRoll + digits, hour: hour, minute: minute, stop: stop)
        } else {
            return nil
        }
    }

    /// `A001_1530_24mm`
    public var stem: String {
        let head: String
        switch series {
        case .photo:
            head = String(format: "P%04d", number)
        case .video:
            // After Z999 the roll stays at Z and the number grows, because a name must never repeat.
            let roll = min((number - 1) / Self.takesPerRoll, Self.rolls.count - 1)
            head = String(Self.rolls[roll]) + String(format: "%03d", number - roll * Self.takesPerRoll)
        }
        return head + String(format: "_%02d%02d_%dmm", hour, minute, stop.rawValue)
    }

    /// `A001_1530_24mm_LOG2.mov`
    public func take(_ kind: TakeKind) -> String { "\(stem)_\(kind.rawValue).mov" }

    /// `P0001_1530_24mm.dng`, or `.heic` for Apple's finished picture.
    public func photo(_ mode: PhotoMode) -> String { stem + (mode == .heif48 ? ".heic" : ".dng") }

    /// `A001_1530_24mm.json`
    public var sidecar: String { stem + ".json" }

    /// `A001_1530_24mm_LOOK-day250-print83.mov`, or `.heic` for a photo. `existing` is what the folder holds: a
    /// second copy with the same look, or a look with a similar name, gets `-2`, so nothing is overwritten.
    /// `ending` is for a photo that isn't HEIC, such as `.jpg`.
    public func finished(lookID: String, existing: some Sequence<String>, ending: String? = nil) -> String {
        let prefix = ["film.", "cube.", SavedLookName.prefix].first { lookID.hasPrefix($0) } ?? ""
        let id = lookID.dropFirst(prefix.count)
        // Looks that tony saved may hold characters that Windows doesn't allow in a file name.
        let safe = String(id.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let ending = ending ?? (series == .photo ? ".heic" : ".mov")
        let taken = Set(existing)
        var name = "\(stem)_LOOK-\(safe)\(ending)"
        var copy = 2
        while taken.contains(name) {
            name = "\(stem)_LOOK-\(safe)-\(copy)\(ending)"
            copy += 1
        }
        return name
    }

    private static let rolls = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    private static let takesPerRoll = 999
}
