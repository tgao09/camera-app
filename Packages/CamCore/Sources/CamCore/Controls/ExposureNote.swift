import Foundation

extension ExposureResolution {
    /// One line for the person when the camera didn't take a request as it was. nil when nothing changed.
    public var note: String? {
        if wasRefused { return "The camera can’t use these values together. Nothing changed." }
        if madeManual.isEmpty && madeAuto.isEmpty { return nil }
        // The camera only gives back the iris, and does so without other changes only when all three were manual.
        let reason = madeManual.isEmpty ? "This mode can’t lock all three." : "This mode can’t mix auto and manual that way."
        return ([reason] + [Self.sentence(madeAuto, "on auto"), Self.sentence(madeManual, "now manual")]
            .compactMap { $0 }).joined(separator: " ")
    }

    private static func sentence(_ controls: [ExposureControl], _ state: String) -> String? {
        let names = controls.map { control in
            switch control {
            case .iris: "the iris"
            case .shutter: "the shutter"
            case .iso: "ISO"
            }
        }
        guard let last = names.last else { return nil }
        let list = names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last
        return list.prefix(1).uppercased() + list.dropFirst() + (names.count == 1 ? " is " : " are ") + state + "."
    }
}
