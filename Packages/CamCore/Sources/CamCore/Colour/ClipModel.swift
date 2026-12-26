import Foundation

/// Where one colour channel goes flat, as a function of ISO.
public struct ClipModel: Codable, Hashable, Sendable {
    public var headroomStops: Double   // H0, stops above middle grey at low ISO
    public var kneeISO: Double         // above this the clip point climbs one stop per doubling
    public init(headroomStops: Double, kneeISO: Double) {
        self.headroomStops = headroomStops
        self.kneeISO = kneeISO
    }
    public func code(iso: Double) -> Double {
        let stops = headroomStops + max(0, log2(iso / kneeISO))
        return min(1, AppleLog.encode(0.18 * exp2(stops)))
    }
}

public struct ClipSample: Codable, Hashable, Sendable {
    public var iso: Double
    public var code: Double
    public init(iso: Double, code: Double) {
        self.iso = iso
        self.code = code
    }
}

public enum ClipCurve: Codable, Hashable, Sendable {
    case model(ClipModel, rms: Double)
    case samples([ClipSample])     // sorted by ISO, codes never fall

    public func code(iso: Double) -> Double {
        switch self {
        case .model(let model, _):
            return model.code(iso: iso)
        case .samples(let list):
            guard let first = list.first, let last = list.last else { return 1 }
            if iso <= first.iso { return first.code }
            if iso >= last.iso { return last.code }
            let upper = list.firstIndex { $0.iso >= iso }!
            let a = list[upper - 1], b = list[upper]
            let t = log2(iso / a.iso) / log2(b.iso / a.iso)
            return a.code + t * (b.code - a.code)
        }
    }

    /// Two-number fit. Falls back to the measured points when the model misses by more than 0.006 RMS.
    public static func fit(_ samples: [ClipSample]) -> ClipCurve? {
        let sorted = samples.sorted { $0.iso < $1.iso }
        let usable = sorted.filter { $0.code < 0.995 }   // codes at the ceiling carry no information
        guard usable.count >= 4 else { return nil }
        func rms(_ h0: Double, _ knee: Double) -> Double {
            let model = ClipModel(headroomStops: h0, kneeISO: knee)
            let sum = usable.reduce(0) { $0 + pow(model.code(iso: $1.iso) - $1.code, 2) }
            return (sum / Double(usable.count)).squareRoot()
        }
        func bestH0(_ knee: Double) -> (h0: Double, rms: Double) {
            var lo = 1.0, hi = 6.0
            let g = (5.0.squareRoot() - 1) / 2
            for _ in 0..<40 {
                let a = hi - g * (hi - lo), b = lo + g * (hi - lo)
                if rms(a, knee) < rms(b, knee) { hi = b } else { lo = a }
            }
            let h0 = (lo + hi) / 2
            return (h0, rms(h0, knee))
        }
        var best = (h0: 0.0, knee: 0.0, rms: Double.infinity)
        for step in 0...200 {
            let knee = 50 * pow(20, Double(step) / 200)   // 50...1000, evenly spaced in log
            let candidate = bestH0(knee)
            if candidate.rms < best.rms { best = (candidate.h0, knee, candidate.rms) }
        }
        if best.rms <= 0.006 {
            return .model(ClipModel(headroomStops: best.h0, kneeISO: best.knee), rms: best.rms)
        }
        var running = 0.0
        return .samples(sorted.map { sample in
            running = max(running, sample.code)
            return ClipSample(iso: sample.iso, code: running)
        })
    }
}

public struct ZebraThresholds: Hashable, Sendable {
    public var red: Double      // at or above: this channel is clipped
    public var amber: Double    // at or above, below red: within a third of a stop
    public init(clipCode: Double) {
        red = clipCode - 2.0 / 876
        amber = AppleLog.encode(AppleLog.decode(clipCode) * exp2(-1.0 / 3))
    }
}
