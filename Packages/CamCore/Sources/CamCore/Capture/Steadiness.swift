import Foundation

/// How much iOS steadies the picture while it is recorded. The app adds nothing of its own to that.
public enum Steadiness: String, Codable, CaseIterable, Sendable {
    case off, standard, strong

    public var title: String {
        switch self {
        case .off: "Off"
        case .standard: "Standard"
        case .strong: "Strong"
        }
    }

    /// Apple's modes for this, best first, by their names in `FormatRecord.stabilization`.
    private var wanted: [String] {
        switch self {
        case .off: []
        case .standard: ["standard"]
        case .strong: ["cinematicExtendedEnhanced", "cinematicExtended", "cinematic"]
        }
    }

    /// The mode for the frames that go into the file. nil = this format has none, and the picture isn't steadied.
    public func recordingMode(offered: [String]) -> String? { wanted.first(where: offered.contains) }

    /// The mode for the live picture beside it. The recorded frames come late, so the screen gets frames of its own. Apple
    /// made one mode for that. Without it, the standard one is close: it crops too, and has little delay.
    public func previewMode(offered: [String]) -> String? {
        self == .off ? nil : ["previewOptimized", "standard"].first(where: offered.contains)
    }
}

extension CaptureMode {
    /// RAW and photos stay as the sensor sees them.
    public var canBeSteadied: Bool { if case .video(let mode) = self { mode.usesAppleLog } else { false } }
}
