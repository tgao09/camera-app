import Foundation

/// Every folder and file of the app. Each function creates the folder if it is missing, also while the app runs,
/// because the Files app and Apple Devices can delete them at any time.
struct AppFolders: Sendable {
    let documents: URL      // visible in the Files app and on Windows
    let support: URL        // Application Support, hidden

    static let standard = AppFolders(documents: .documentsDirectory, support: .applicationSupportDirectory)

    /// A new empty place for one test or preview.
    static func temporary() -> AppFolders {
        let root = URL.temporaryDirectory.appending(path: "ProCam-\(UUID().uuidString)", directoryHint: .isDirectory)
        return AppFolders(documents: root.appending(path: "Documents", directoryHint: .isDirectory),
                          support: root.appending(path: "Support", directoryHint: .isDirectory))
    }

    // MARK: Documents

    func takes(on date: Date = .now) throws -> URL { try folder(documents, "Takes", Self.day(date)) }
    func photos(on date: Date = .now) throws -> URL { try folder(documents, "Photos", Self.day(date)) }
    /// All days, for the library.
    func allTakes() throws -> URL { try folder(documents, "Takes") }
    func allPhotos() throws -> URL { try folder(documents, "Photos") }
    /// Where `.cube` files from Windows are dropped.
    func droppedLUTs() throws -> URL { try folder(documents, "LUTs") }
    func reports() throws -> URL { try folder(documents, "Reports") }

    // MARK: Application Support

    func importedLUTs() throws -> URL { try folder(support, "LUTs") }
    func savedLooks() throws -> URL { try folder(support, "Looks") }
    func settingsFile() throws -> URL { try supportFile("settings.json") }
    func brokenSettingsFile() throws -> URL { try supportFile("settings-broken.json") }
    func calibrationFile() throws -> URL { try supportFile("calibration.json") }
    func queueFile() throws -> URL { try supportFile("queue.json") }
    func developingFile() throws -> URL { try supportFile("developing.json") }
    func benchFile() throws -> URL { try supportFile("bench.json") }
    func runMarkerFile() throws -> URL { try supportFile("running.json") }

    // MARK: Helpers

    /// Makes the visible folders at launch, so tony finds them from Windows before the first take.
    func createVisible() throws {
        _ = try allTakes()
        _ = try allPhotos()
        _ = try droppedLUTs()
        _ = try reports()
    }

    /// "2026-12-26" in the phone's time zone, whatever calendar and language the phone uses.
    static func day(_ date: Date, in zone: TimeZone = .current) -> String {
        let part = parts(date, zone)
        return "\(pad(part.year, 4))-\(pad(part.month))-\(pad(part.day))"
    }

    /// "2026-12-26-1530"
    static func minute(_ date: Date, in zone: TimeZone = .current) -> String {
        let part = parts(date, zone)
        return "\(day(date, in: zone))-\(pad(part.hour))\(pad(part.minute))"
    }

    private static func parts(_ date: Date, _ zone: TimeZone) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    }

    private static func pad(_ number: Int?, _ digits: Int = 2) -> String {
        let text = String(number ?? 0)
        return String(repeating: "0", count: max(0, digits - text.count)) + text
    }

    private func supportFile(_ name: String) throws -> URL {
        try folder(support).appending(path: name, directoryHint: .notDirectory)
    }

    private func folder(_ base: URL, _ names: String...) throws -> URL {
        let url = names.reduce(base) { $0.appending(path: $1, directoryHint: .isDirectory) }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
