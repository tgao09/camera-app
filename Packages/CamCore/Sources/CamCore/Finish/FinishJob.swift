import Foundation

public enum FinishPreset: String, Codable, CaseIterable, Sendable {
    case share      // HEVC, small enough to send
    case master     // ProRes 422 HQ, for more editing
    case log        // stays Apple Log 2, with nothing but light effects added, for grading

    /// The ones that show a look. Automatic exports are always one of these.
    public static let graded: [FinishPreset] = [.share, .master]

    public var title: String {
        switch self {
        case .share: "Share"
        case .master: "Master"
        case .log: "Log 2"
        }
    }
    public var details: String { codec == .hevc10 ? "HEVC 10-bit" : codec.title }
    public var codec: VideoCodec {
        switch self {
        case .share: .hevc10
        case .master: .proRes422HQ
        case .log: .proRes422LT
        }
    }

    /// For HEVC. 60 Mbit/s for 4K, less for smaller pictures, more above 30 frames a second.
    public static func hevcBitsPerSecond(width: Int, height: Int, fps: Double) -> Int {
        let share = Double(width * height) / Double(3840 * 2160)
        return max(8_000_000, Int(60_000_000 * share * max(1, fps / 30)))
    }

    /// How large the file will get, sound left out.
    public func estimatedBytes(width: Int, height: Int, fps: Double, seconds: Double) -> Int64 {
        let bits = switch self {
        case .share: Double(Self.hevcBitsPerSecond(width: width, height: height, fps: fps))
        case .master, .log: Double(width * height) * fps * StorageEstimate.bitsPerPixel(codec)
        }
        return Int64(min(max(0, bits * seconds / 8), 1e15))
    }
}

/// One finished copy that is still to be made. It names the take by its ID, because files can be renamed meanwhile.
public struct FinishJob: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var takeID: UUID
    public var look: Look
    public var preset: FinishPreset
    public var framing: FramingGuide    // what the copy is cropped to, `.none` = the full picture
    public var seed: UInt32             // the grain, so that a copy made again looks the same
    public var addedAt: Date
    /// Starts without an end. More than one means that the app died with it.
    public var starts = 0
    /// The shot is made to stand still. nil in queues from before.
    public var holdsStill: Bool?
    /// 0...1: lines that a wide lens has bent are made straight. nil = not at all.
    public var straighten: Double?
    /// Why it couldn't be made, in plain words. It then waits for tony.
    public var problem: String?

    public init(id: UUID = UUID(), takeID: UUID, look: Look, preset: FinishPreset, framing: FramingGuide = .none,
                seed: UInt32, holdsStill: Bool? = nil, straighten: Double? = nil,
                addedAt: Date = Date()) {
        self.id = id
        self.takeID = takeID
        self.look = look
        self.preset = preset
        self.framing = framing
        self.seed = seed
        self.holdsStill = holdsStill
        self.straighten = straighten
        self.addedAt = addedAt
    }
}

/// An export that is done, so the library can say where it went.
public struct FinishedExport: Codable, Hashable, Sendable, Identifiable {
    /// That of its job.
    public var id: UUID
    /// The folder of its day inside Takes.
    public var folder: String
    public var fileName: String
    public var title: String
    public var isInPhotos: Bool
    /// What didn't work out although the file is fine, in plain words. nil also in files from before.
    public var note: String?

    public init(id: UUID, folder: String, fileName: String, title: String, isInPhotos: Bool = false, note: String? = nil) {
        self.id = id
        self.folder = folder
        self.fileName = fileName
        self.title = title
        self.isInPhotos = isInPhotos
        self.note = note
    }

    /// The way there in the Files app.
    public var place: String { "On My iPhone > ProCam > Takes > \(folder)" }
}

/// The finished copies in the order they are made. A job leaves the queue only when its file is complete or tony removes it,
/// so one that was interrupted starts again by itself.
public struct FinishQueue: Codable, Hashable, Sendable {
    public static let currentVersion = 1
    /// A file that ends the app would do so at every launch.
    public static let startLimit = 2
    /// How many finished exports stay in the list.
    public static let mostDone = 10

    public private(set) var version = FinishQueue.currentVersion
    public private(set) var jobs: [FinishJob] = []
    /// How fast the last copy was made, for the estimate of the next.
    public private(set) var pixelsPerSecond: Double?

    private var doneExports: [FinishedExport]?       // nil in files from before
    /// Newest first, until they are taken off the list.
    public var done: [FinishedExport] { doneExports ?? [] }

    public init() {}

    /// Reads the file from the last run. A job that was running when the app died too often stops here.
    public init(jsonData: Data) throws {
        self = try SidecarJSON.decode(FinishQueue.self, from: jsonData, newest: Self.currentVersion)
        for index in jobs.indices where jobs[index].starts >= Self.startLimit && jobs[index].problem == nil {
            jobs[index].problem = "ProCam closed \(jobs[index].starts) times during this copy."
        }
    }

    public func jsonData() throws -> Data { try SidecarJSON.encode(self) }

    /// The first one that has no problem.
    public var next: FinishJob? { jobs.first { $0.problem == nil } }

    public func contains(_ id: UUID) -> Bool { jobs.contains { $0.id == id } }

    public mutating func add(_ job: FinishJob) { jobs.append(job) }
    public mutating func remove(_ id: UUID) { jobs.removeAll { $0.id == id } }

    /// Save the queue right after this, or a crash isn't noticed.
    public mutating func started(_ id: UUID) { change(id) { $0.starts += 1 } }
    /// It waits. If the app ends now, that isn't the copy's fault.
    public mutating func held(_ id: UUID) { change(id) { $0.starts = max(0, $0.starts - 1) } }
    /// It stopped halfway, because the app was left.
    public mutating func interrupted(_ id: UUID) { change(id) { $0.starts = 0 } }
    public mutating func failed(_ id: UUID, problem: String) {
        change(id) {
            $0.starts = 0
            $0.problem = problem
        }
    }
    public mutating func tryAgain(_ id: UUID) {
        change(id) {
            $0.starts = 0
            $0.problem = nil
        }
    }

    public mutating func finished(_ id: UUID, pixelsPerSecond: Double?, export: FinishedExport? = nil) {
        remove(id)
        guard let export else { return keep(pixelsPerSecond) }
        // An older one with this name was deleted, or the name would have been taken.
        let others = done.filter { $0.folder != export.folder || $0.fileName != export.fileName }
        doneExports = Array(([export] + others).prefix(Self.mostDone))
        keep(pixelsPerSecond)
    }

    private mutating func keep(_ pixelsPerSecond: Double?) {
        if let pixelsPerSecond, pixelsPerSecond.isFinite, pixelsPerSecond > 0 { self.pixelsPerSecond = pixelsPerSecond }
    }

    /// Only from the list. The file stays.
    public mutating func removeDone(_ id: UUID) { doneExports = done.filter { $0.id != id } }
    public mutating func savedToPhotos(_ id: UUID) {
        doneExports = done.map {
            var export = $0
            if export.id == id { export.isInPhotos = true }
            return export
        }
    }

    private mutating func change(_ id: UUID, _ change: (inout FinishJob) -> Void) {
        if let index = jobs.firstIndex(where: { $0.id == id }) { change(&jobs[index]) }
    }
}
