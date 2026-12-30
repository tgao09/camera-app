import Foundation

/// Counts the 10-bit Log codes of red, green and blue in the middle of Log 2 frames, one bin per code.
public struct ClipHistogram: Equatable, Sendable {
    public static let binCount = 1024
    /// One stop above middle grey. A flat area below it can't be a clip point: black is flat too, and stays where it is
    /// with half the light, so a covered lens would pass as a lamp.
    public static let lowestClip = 64 + 876 * AppleLog.encode(0.36)

    public enum Channel: Int, CaseIterable, Sendable { case red, green, blue }

    /// A flat top: many pixels with nearly the same code, and hardly any above it.
    public struct Plateau: Equatable, Sendable {
        public var code: Double         // 10-bit, with a fraction
        public var share: Double        // of all pixels, 0...1
    }

    public private(set) var counts = [UInt32](repeating: 0, count: 3 * binCount)
    public private(set) var pixels = 0

    public init() {}

    public mutating func merge(_ other: ClipHistogram) {
        for index in counts.indices { counts[index] += other.counts[index] }
        pixels += other.pixels
    }

    public mutating func add(y: Double, cb: Double, cr: Double) {
        let code = rgbCode(y: y, cb: cb, cr: cr)
        for (channel, value) in [code.r, code.g, code.b].enumerated() {
            let bin = Int(min(max((64 + 876 * value).rounded(), 0), Double(Self.binCount - 1)))
            counts[channel * Self.binCount + bin] += 1
        }
        pixels += 1
    }

    /// Every fourth pixel of every fourth row in the central quarter of a two-plane 10-bit frame, whose samples sit in
    /// the high bits of 16. `chromaHeight` tells 4:2:0 from 4:2:2. Runs on the media queue, so it has to be quick.
    public mutating func add(luma: UnsafeRawPointer, lumaStride: Int, chroma: UnsafeRawPointer, chromaStride: Int,
                             width: Int, height: Int, chromaHeight: Int) {
        guard width >= 8, height >= 8, chromaHeight > 0 else { return }
        let chromaStep = chromaHeight < height ? 2 : 1
        // The same matrix as `rgbCode`, in steps of 10-bit luma.
        let scale: Float = 876.0 / 896
        let redV = 1.4746 * scale, greenU = -0.164553 * scale, greenV = -0.571353 * scale, blueU = 1.8814 * scale
        let columns = width / 4..<width - width / 4, rows = height / 4..<height - height / 4
        var seen = 0
        counts.withUnsafeMutableBufferPointer { counts in
            func count(_ code: Float, _ channel: Int) {
                counts[channel * Self.binCount + Int(min(max(code + 0.5, 0), 1023))] += 1
            }
            for y in stride(from: rows.lowerBound, to: rows.upperBound, by: 4) {
                let lumaRow = luma + y * lumaStride
                let chromaRow = chroma + min(y / chromaStep, chromaHeight - 1) * chromaStride
                for x in stride(from: columns.lowerBound, to: columns.upperBound, by: 4) {
                    let level = Float(lumaRow.loadUnaligned(fromByteOffset: x * 2, as: UInt16.self) >> 6)
                    let pair = chromaRow.loadUnaligned(fromByteOffset: x / 2 * 4, as: UInt32.self)
                    let u = Float((pair & 0xFFFF) >> 6) - 512, v = Float(pair >> 22) - 512
                    count(level + redV * v, 0)
                    count(level + greenU * u + greenV * v, 1)
                    count(level + blueU * u, 2)
                    seen += 1
                }
            }
        }
        pixels += seen
    }

    /// The highest code with at least 20% of the pixels within 2 codes of it, moved to the middle of its pixels.
    /// Without that last step the answer is up to 2 codes too high, and the red zebras would miss half the lamp.
    public func plateau(_ channel: Channel) -> Plateau? {
        guard pixels > 0 else { return nil }
        let bins = counts[(channel.rawValue * Self.binCount)..<((channel.rawValue + 1) * Self.binCount)].map(Double.init)
        func window(_ centre: Int) -> ClosedRange<Int> { max(0, centre - 2)...min(bins.count - 1, centre + 2) }
        func amount(_ centre: Int) -> Double { window(centre).reduce(0) { $0 + bins[$1] } }
        guard var centre = bins.indices.last(where: { amount($0) >= 0.2 * Double(pixels) }) else { return nil }
        var mean = Double(centre)
        for _ in 0..<10 {
            mean = window(centre).reduce(0) { $0 + bins[$1] * Double($1) } / amount(centre)
            let next = Int(mean.rounded())
            if next == centre { break }
            centre = next
        }
        guard mean >= Self.lowestClip else { return nil }
        return Plateau(code: mean, share: amount(centre) / Double(pixels))
    }

    /// How much of the area sits at its own brightest level, in the channel where that is least. It is close to 0 in
    /// an ordinary picture and in a dark one, and grows as a lamp that is too bright fills the area. The brightest 0.2% may be sparkle.
    public var shareAtTop: Double {
        guard pixels > 0 else { return 0 }
        return Channel.allCases.map { channel in
            let first = channel.rawValue * Self.binCount
            var above = 0.0, top = Self.binCount - 1
            while top > 0, above + Double(counts[first + top]) < 0.002 * Double(pixels) {
                above += Double(counts[first + top])
                top -= 1
            }
            guard Double(top) >= Self.lowestClip else { return 0 }
            let near = counts[(first + max(0, top - 6))..<(first + Self.binCount)].reduce(0.0) { $0 + Double($1) }
            return near / Double(pixels)
        }.min() ?? 0
    }
}

/// The flat tops of a few frames, and what the camera was set to.
public struct ClipReading: Equatable, Sendable {
    public var iso: Double
    public var shutterSeconds: Double
    public var aperture: Double
    public var kelvin: Double
    public var red: ClipHistogram.Plateau?
    public var green: ClipHistogram.Plateau?
    public var blue: ClipHistogram.Plateau?

    public init(_ histogram: ClipHistogram, iso: Double, shutterSeconds: Double, aperture: Double, kelvin: Double) {
        self.iso = iso
        self.shutterSeconds = shutterSeconds
        self.aperture = aperture
        self.kelvin = kelvin
        red = histogram.plateau(.red)
        green = histogram.plateau(.green)
        blue = histogram.plateau(.blue)
    }

    public var isFlatInAllChannels: Bool { red != nil && green != nil && blue != nil }
    /// Light on the sensor, compared with other readings of the same lamp.
    public var light: Double { aperture > 0 ? shutterSeconds / (aperture * aperture) : 0 }
}

/// One measured point, as Log codes from 0 to 1. A channel without a proven clip point is nil.
public struct ClipPoint: Codable, Hashable, Sendable {
    public var iso: Double
    public var shutterSeconds: Double
    public var aperture: Double
    public var kelvin: Double
    public var red: Double?
    public var green: Double?
    public var blue: Double?

    /// Takes the flat tops as they are, for a reading that surely had enough light.
    public init(_ reading: ClipReading) {
        iso = reading.iso
        shutterSeconds = reading.shutterSeconds
        aperture = reading.aperture
        kelvin = reading.kelvin
        func code(_ plateau: ClipHistogram.Plateau?) -> Double? { plateau.map { ($0.code - 64) / 876 } }
        red = code(reading.red)
        green = code(reading.green)
        blue = code(reading.blue)
    }

    /// `half` is the same lamp with half the shutter time. A real clip point stays where it is, a bright wall moves.
    /// If the iris moved in between, the two can't be compared.
    public init(_ full: ClipReading, confirmedBy half: ClipReading) {
        self.init(full)
        let isSameIris = abs(full.aperture - half.aperture) <= 0.01 * full.aperture
        func holds(_ a: ClipHistogram.Plateau?, _ b: ClipHistogram.Plateau?) -> Bool {
            guard isSameIris, let a, let b else { return false }
            return abs(a.code - b.code) <= 2
        }
        if !holds(full.red, half.red) { red = nil }
        if !holds(full.green, half.green) { green = nil }
        if !holds(full.blue, half.blue) { blue = nil }
    }

    /// A step that was left out, because the lamp is too weak for it.
    public init(leftOutAtISO iso: Double, shutterSeconds: Double, aperture: Double, kelvin: Double) {
        self.iso = iso
        self.shutterSeconds = shutterSeconds
        self.aperture = aperture
        self.kelvin = kelvin
    }

    public var isComplete: Bool { red != nil && green != nil && blue != nil }

    /// True when all channels of the same lamp still clip at this point's codes with less light.
    public func stillHolds(in dimmer: ClipReading) -> Bool {
        let point = ClipPoint(dimmer)
        return zip([red, green, blue], [point.red, point.green, point.blue]).allSatisfy { a, b in
            guard let a, let b else { return false }
            return abs(a - b) * 876 <= 2
        }
    }
}

/// A point measured again with one thing changed. The clip point should not care.
public struct ClipVariant: Codable, Hashable, Sendable {
    public enum Change: String, Codable, Sendable { case iris, shutter, whiteBalance }
    public var change: Change
    public var point: ClipPoint
    public init(_ change: Change, _ point: ClipPoint) {
        self.change = change
        self.point = point
    }

    public var name: String {
        switch change {
        case .iris: "f/" + point.aperture.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US")))
        case .shutter: "1/\(Int((1 / max(point.shutterSeconds, 1e-6)).rounded())) s"
        case .whiteBalance: "\(Int(point.kelvin.rounded())) K"
        }
    }
}

/// Everything measured on one lens, and the calibration that follows from it.
public struct ClipMeasurement: Sendable {
    public static let isoSteps: [Double] = [55, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600,
                                            2000, 2500, 3200, 5280]
    public static let variantISOs: [Double] = [100, 800]
    public static let kelvin = 5600.0, otherKelvin = 3200.0

    public var lens: Lens
    public var points: [ClipPoint] = []         // also those without a result
    public var variants: [ClipVariant] = []
    public var irisWasAutomatic = false

    public init(lens: Lens) { self.lens = lens }

    /// The point at 1/48 s and 5600 K that belongs to a step of `isoSteps`.
    public func reference(iso: Double) -> ClipPoint? { points.first { abs($0.iso - iso) <= 0.05 * iso } }

    /// nil when no channel has the 4 good points that a curve needs. The built-in one stays then.
    public func calibration(measuredAt date: Date) -> LensCalibration? {
        func fit(_ channel: KeyPath<ClipPoint, Double?>) -> ClipCurve? {
            ClipCurve.fit(points.compactMap { point in
                point[keyPath: channel].map { ClipSample(iso: point.iso, code: $0) }
            })
        }
        let curves = [fit(\.red), fit(\.green), fit(\.blue)]
        guard curves.contains(where: { $0 != nil }) else { return nil }
        let usual = LensCalibration.builtIn(lens)
        var notes = notes
        for (name, curve) in zip(["Red", "Green", "Blue"], curves) where curve == nil {
            notes.insert("\(name) has too few good points and keeps the default.", at: 0)
        }
        return LensCalibration(lens: lens, red: curves[0] ?? usual.red, green: curves[1] ?? usual.green,
                               blue: curves[2] ?? usual.blue, kelvin: Self.kelvin, measuredAt: date, notes: notes)
    }

    /// What the person should know about the result, in plain words.
    private var notes: [String] {
        var notes: [String] = []
        if irisWasAutomatic {
            notes.append("The phone kept the iris on auto, so other f-numbers weren't compared.")
        }
        let missing = points.filter { !$0.isComplete }.map { "\(Int($0.iso.rounded()))" }
        if !missing.isEmpty {
            notes.append("ISO \(missing.joined(separator: ", ")): the lamp wasn't bright enough or moved away.")
        }
        for variant in variants {
            let iso = Int(variant.point.iso.rounded())
            guard let reference = reference(iso: variant.point.iso) else { continue }
            let pairs = [(reference.red, variant.point.red), (reference.green, variant.point.green),
                         (reference.blue, variant.point.blue)]
            let moves = pairs.compactMap { pair in pair.0.flatMap { a in pair.1.map { ($0 - a) * 876 } } }
            guard let largest = moves.max(by: { abs($0) < abs($1) }) else {
                notes.append("\(variant.name) at ISO \(iso): not enough light to compare.")
                continue
            }
            if abs(largest) > 4 {
                let direction = largest < 0 ? "lower" : "higher"
                notes.append("\(variant.name) at ISO \(iso): clips \(Int(abs(largest).rounded())) codes \(direction).")
            }
        }
        return notes
    }
}

extension BayerPacking {
    /// How many samples sit at the sensor's white level, 0...1. `groups` come from the blown middle of a RAW frame,
    /// where `detect` often can't tell the order. Then the order that finds more white counts: read the wrong way,
    /// other values don't line up at the top by chance. nil when the levels make no sense.
    public static func shareAtWhite(_ groups: [(UInt32, UInt32, UInt32)], black: Double, white: Double) -> Double? {
        guard !groups.isEmpty, black >= 0, white > black else { return nil }
        let scale = white > 4095 ? 16.0 : 1        // the same rule as in `BayerParameters`
        let limit = UInt16(min(max((black + 0.98 * (white - black)) / scale, 0), 4095))
        func share(_ packing: BayerPacking) -> Double {
            var hits = 0
            for (w0, w1, w2) in groups {
                for bytes in [w0 & 0xFFFFFF, w0 >> 24 | (w1 & 0xFFFF) << 8, w1 >> 16 | (w2 & 0xFF) << 16, w2 >> 8] {
                    let pair = packing.pair(bytes)
                    hits += (pair.0 >= limit ? 1 : 0) + (pair.1 >= limit ? 1 : 0)
                }
            }
            return Double(hits) / Double(groups.count * 8)
        }
        if let known = detect(groups) { return share(known) }
        return allCases.map(share).max()
    }
}
