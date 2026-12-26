import Foundation

/// What this build is. The build script stamps the number and the commit into Info.plist.
enum AppInfo {
    static let version = string("CFBundleShortVersionString")
    static let build = string("CFBundleVersion")
    static let commit = string("ProCamCommit")
    static let versionText = "Version \(version) (\(build))"

    private static func string(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "unknown"
    }
}
