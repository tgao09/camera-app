import Foundation
import Synchronization

/// The parts of the report file. docs/spec/10-tests-and-report.md shows what each one holds.
enum ReportSection: String, CaseIterable, Sendable {
    case app, device, proStorage, drive, camera, formats, checks, takes, calibration, settings, log
}

/// Collects the parts of the report and writes them into one JSON file.
final class ReportStore: Sendable {
    static let schema = 1

    private let sections = Mutex<[ReportSection: any Encodable & Sendable]>([:])

    init() {}

    /// Replaces what was there. A section set here wins over the one `ReportModel` fills in by itself.
    func set(_ section: ReportSection, _ value: any Encodable & Sendable) {
        sections.withLock { $0[section] = value }
    }

    func remove(_ section: ReportSection) {
        sections.withLock { $0[section] = nil }
    }

    /// Writes `report-<date>-<time>.json`. `basics` fills the sections that nobody has set.
    func export(to folder: URL, basics: [ReportSection: any Encodable & Sendable] = [:], date: Date = .now) throws -> URL {
        let all = basics.merging(sections.withLock { $0 }) { _, set in set }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        // JSON has no infinity. One odd measurement must not cost the whole report.
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf",
                                                                      nan: "nan")
        // Lists are always there, so a reader never has to ask whether they exist.
        var file: [String: AnyEncodable] = ["schema": AnyEncodable(value: Self.schema)]
        for section in [ReportSection.formats, .checks, .takes, .calibration, .log] {
            file[section.rawValue] = AnyEncodable(value: [String]())
        }
        for (section, value) in all {
            let part = AnyEncodable(value: value)
            do {
                _ = try encoder.encode([part])
                file[section.rawValue] = part
            } catch {
                Log.error(.app, "report section left out", ["section": section.rawValue, "error": "\(error)"])
            }
        }
        let url = Self.unusedName(in: folder, date: date)
        try encoder.encode(file).write(to: url, options: .atomic)
        return url
    }

    /// Two reports in one minute get different names.
    private static func unusedName(in folder: URL, date: Date) -> URL {
        let stem = "report-\(AppFolders.minute(date))"
        var url = folder.appending(path: "\(stem).json", directoryHint: .notDirectory)
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appending(path: "\(stem)-\(number).json", directoryHint: .notDirectory)
            number += 1
        }
        return url
    }
}

private struct AnyEncodable: Encodable {
    let value: any Encodable & Sendable

    func encode(to encoder: any Encoder) throws {
        // Through a container, so the encoder's own rules for dates also apply to the value itself.
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}
