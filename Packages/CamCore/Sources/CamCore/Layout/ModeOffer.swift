import Foundation

/// One entry of the mode sheet: a kind of video with everything it can be recorded at.
public struct ModeOffer: Hashable, Identifiable, Sendable {
    public struct ID: Hashable, Sendable {
        public var source: VideoMode.Source
        public var codec: VideoCodec
        public var width: Int
        public var height: Int
        init(_ mode: VideoMode) {
            source = mode.source
            codec = mode.codec
            width = mode.width
            height = mode.height
        }
    }

    public let id: ID
    /// The same but for the frame rate. Never empty.
    public private(set) var modes: [VideoMode]

    /// Groups what a lens offers, in the order of `modes`.
    public static func list(_ modes: [VideoMode]) -> [ModeOffer] {
        var offers: [ModeOffer] = []
        for mode in modes {
            if let index = offers.firstIndex(where: { $0.id == ID(mode) }) {
                if !offers[index].modes.contains(mode) { offers[index].modes.append(mode) }
            } else {
                offers.append(ModeOffer(id: ID(mode), modes: [mode]))
            }
        }
        return offers
    }

    /// "Open gate RAW, 4224 x 3024". The 4K is already in the name of the other one.
    public var title: String {
        id.source == .log2 ? id.source.title : "\(id.source.title), \(id.width) x \(id.height)"
    }

    /// This kind of video at the wanted frame rate, or at the closest one it has.
    public func mode(at rate: FrameRate) -> VideoMode? {
        modes.first { $0.rate == rate }
            ?? modes.min { abs($0.rate.value - rate.value) < abs($1.rate.value - rate.value) }
    }
}

extension VideoCodec {
    public var title: String {
        switch self {
        case .proRes422HQ: "ProRes 422 HQ"
        case .proRes422: "ProRes 422"
        case .proRes422LT: "ProRes 422 LT"
        case .proResRAW: "ProRes RAW"
        case .hevc10: "HEVC 10-bit"
        }
    }

    /// Inside the phone, iOS only takes ProRes into the reserved space. HEVC goes into the app's folder.
    public var usesProStorage: Bool { self != .hevc10 }
}

extension VideoMode {
    /// "5.3 GB a minute, 7 min in the reserved space", or why it can't be recorded right now.
    /// `freeDiskBytes` is the space where the file goes. nil = it couldn't be read, so there is no time to show.
    /// The time is the one the main screen shows, because both ask `RecordGate`.
    public func spaceText(storage: ProStorageState, freeDiskBytes: Int64?, measuredBytesPerSecond: Double?,
                          onDrive: Bool = false) -> String {
        let usesProStorage = codec.usesProStorage && !onDrive
        let measured = measuredBytesPerSecond.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let perMinute = (measured ?? StorageEstimate.bytesPerSecond(self)) * 60
        let size = String(format: "%.1f GB a minute", perMinute / 1e9)
        guard usesProStorage || freeDiskBytes != nil else { return size }
        switch RecordGate.check(mode: self, usesProStorage: usesProStorage, storage: storage,
                                freeDiskBytes: freeDiskBytes ?? 0, isDrive: onDrive, measuredBytesPerSecond: measured, isRecording: false) {
        case .ready(let seconds?):
            let place = onDrive ? "on the drive" : usesProStorage ? "in the reserved space" : "in the free space"
            return "\(size), \(TimeLeft.duration(seconds)) \(place)"
        case .ready(nil), .stopNow:
            return size
        case .blocked(let reason, _):
            return "\(size). \(reason.text)"
        }
    }
}
