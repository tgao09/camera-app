import Foundation

/// Whether our own Log may be offered on this phone, decided from the results of the test bench.
/// Until bench checks 9 and 12 have passed, the mode stays hidden.
public enum OwnLogOffer: Codable, Hashable, Sendable {
    case offered(OwnLogFacts)
    case hidden(Reason)

    public enum Reason: String, Codable, Sendable {
        case notTested
        case noColourValues     // check 9: the RAW frames don't say how to develop them
        case tooSlow            // check 12
        case notRecorded        // check 12 developed the frames, but no recording of them was made

        public var text: String {
            switch self {
            case .notTested: "Hidden until the phone test has shown that this phone is fast enough."
            case .noColourValues: "Hidden, because the RAW frames of this phone don’t carry the color values it needs."
            case .tooSlow: "Hidden, because this phone didn’t pass every part of the speed test."
            case .notRecorded: "Hidden, because the speed test couldn’t make a recording. Run it again with more free space."
            }
        }
    }

    /// `checks` are the results of one run of the bench.
    public init(_ checks: [BenchCheckResult]) {
        func check(_ id: Int) -> BenchCheckResult? { checks.first { $0.id == id } }
        // Check 9 looks at the frames before it records. So it may know them although its recordings were skipped.
        guard let gate = check(9), var missing = Self.names(gate.values["live.missing"]),
              let speed = check(12), speed.status != .skipped else {
            self = .hidden(.notTested)
            return
        }
        // The levels and the matrix belong to the sensor, so a decoded RAW file may name them in the frame's place.
        // The gains belong to the white balance of the moment, and those of another take would tint the picture.
        var lenses = Lens.allCases
        if !missing.isEmpty {
            // A file may use another scale, so both levels come from the same place.
            let levels: Set = ["black level", "white level"]
            if !missing.isDisjoint(with: levels) { missing.formUnion(levels) }
            guard missing.isDisjoint(with: ["red factor", "blue factor"]),
                  let missingInFile = Self.names(gate.values["rawDual.decoded.missing"]),
                  missing.isDisjoint(with: missingInFile) else {
                self = .hidden(.noColourValues)
                return
            }
            lenses = [.wide24]          // the lens of check 9
        }
        guard speed.status == .passed, let time = speed.values["alone.gpu95thMs"]?.number, time > 0,
              time < BenchRules.mostDevelopMs else {
            self = .hidden(.tooSlow)
            return
        }
        let recorded = [VideoCodec.hevc10, .proRes422HQ].filter { codec in
            (speed.values["\(codec.rawValue).frames"]?.number ?? 0) > 0
        }
        // Check 6 is the one that proves ProRes in the reserved space.
        let codecs = recorded.filter { $0 == .hevc10 || check(6)?.status == .passed }
        guard !codecs.isEmpty else {
            self = .hidden(.notRecorded)
            return
        }
        self = .offered(OwnLogFacts(develop95thMs: time, codecs: codecs, lenses: lenses,
                                    packing: gate.values["live.packing"]?.text.flatMap(BayerPacking.init(rawValue:))))
    }

    /// "none", or names with commas between them.
    private static func names(_ value: BenchValue?) -> Set<String>? {
        guard let text = value?.text else { return nil }
        return text == "none" ? [] : Set(text.components(separatedBy: ", "))
    }

    public func allows(_ mode: VideoMode, lens: Lens) -> Bool {
        guard mode.source == .ownLogOpenGate else { return true }
        guard case .offered(let facts) = self else { return false }
        return facts.codecs.contains(mode.codec) && facts.lenses.contains(lens) && facts.isFastEnough(for: mode.rate)
    }
}

public struct OwnLogFacts: Codable, Hashable, Sendable {
    /// 95 of 100 frames were developed in less than this.
    public var develop95thMs: Double
    /// What check 12 has recorded.
    public var codecs: [VideoCodec]
    public var lenses: [Lens]
    /// nil = the bench saw only black or blown frames.
    public var packing: BayerPacking?

    public init(develop95thMs: Double, codecs: [VideoCodec], lenses: [Lens], packing: BayerPacking?) {
        self.develop95thMs = develop95thMs
        self.codecs = codecs
        self.lenses = lenses
        self.packing = packing
    }

    /// The bench measures at 24 frames a second. A faster rate has to leave the same share of its shorter time free.
    public func isFastEnough(for rate: FrameRate) -> Bool {
        develop95thMs < BenchRules.mostDevelopMs * min(1, 24 / rate.value)
    }
}

/// When a take whose pictures the app makes itself has to end.
public enum OwnPictureRules {
    /// More than 1% of the frames is missing. The first 20 seconds count as 20, so a hiccup at the start is forgiven.
    public static func losesTooMuch(_ lost: Int, of frames: Int, rate: FrameRate) -> Bool {
        Double(lost) >= 0.01 * max(Double(frames), 20 * rate.value)
    }
}

extension VideoMode {
    /// Developing every frame heats the phone more than anything else the app does, so that ends earlier.
    public func isTooHot(at level: ThermalLevel) -> Bool {
        switch level {
        case .nominal, .fair: false
        case .serious: source == .ownLogOpenGate
        case .critical, .shutdown: true
        }
    }

    /// What to know before choosing it. nil = nothing special.
    public var note: String? {
        guard source == .ownLogOpenGate else { return nil }
        return "Experimental. Made from the sensor’s own data, without noise reduction, lens correction or stabilization."
    }
}
