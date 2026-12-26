import Foundation

/// Why a `.cube` file was refused, in words for the screen.
public struct CubeFileError: LocalizedError, Hashable, Sendable {
    public let message: String
    public var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

/// A 3D LUT in the `.cube` text format.
public struct CubeFile: Hashable, Sendable {
    public static let sizes = 2...65
    public static let maximumBytes = 32_000_000
    /// The largest 16-bit float, because the shader's texture holds the table in that format.
    static let maximumValue: Float = 65504

    public var title: String?
    public let size: Int                // points along each side
    public let domainMin: SIMD3<Double>
    public let domainMax: SIMD3<Double>
    /// Red, green, blue for every point. Red changes fastest, then green, then blue.
    public let table: [Float]

    /// Fills the table by asking `colour` for the output at each point of the domain 0...1.
    public init(title: String?, size: Int,
                colour: (Double, Double, Double) -> (Double, Double, Double)) throws {
        guard Self.sizes.contains(size) else { throw Self.badSize }
        var table: [Float] = []
        table.reserveCapacity(size * size * size * 3)
        let last = Double(size - 1)
        for b in 0..<size { for g in 0..<size { for r in 0..<size {
            let out = colour(Double(r) / last, Double(g) / last, Double(b) / last)
            table += [Float(out.0), Float(out.1), Float(out.2)]
        } } }
        guard table.allSatisfy({ abs($0) <= Self.maximumValue }) else {
            throw CubeFileError("The LUT has a value that isn't a usable number.")
        }
        self.title = title
        self.size = size
        self.table = table
        domainMin = .zero
        domainMax = .one
    }

    // MARK: Reading

    public init(data: Data) throws {
        guard data.count <= Self.maximumBytes else {
            throw CubeFileError("The LUT file is larger than 32 MB.")
        }
        var title: String?
        var size: Int?
        var hasCurve = false
        var low = SIMD3<Double>.zero, high = SIMD3<Double>.one
        var table: [Float] = []

        // Works on bytes, because a title may be in any encoding and only the numbers matter. Splitting at both
        // line end characters covers Windows files: the empty line in between is skipped.
        let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]
        let bytes = [UInt8](data.starts(with: byteOrderMark) ? data.dropFirst(3) : data)
        var lineNumber = 0
        var start = 0
        while start < bytes.count {
            var end = start
            while end < bytes.count, bytes[end] != 10, bytes[end] != 13 { end += 1 }
            let line = bytes[start..<end]
            lineNumber += 1
            if end + 1 < bytes.count, bytes[end] == 13, bytes[end + 1] == 10 { end += 1 }
            start = end + 1

            let words = line.split { $0 == 32 || $0 == 9 }
            guard let first = words.first, first.first != UInt8(ascii: "#") else { continue }

            func numbers(_ words: ArraySlice<ArraySlice<UInt8>>, count: Int) throws -> [Double] {
                let values = words.prefix { $0.first != UInt8(ascii: "#") }
                    .map { Double(String(decoding: $0, as: UTF8.self)) }
                guard values.count == count else {
                    throw CubeFileError("Line \(lineNumber) of the LUT should have \(count) numbers.")
                }
                return try values.map {
                    guard let value = $0, abs(value) <= Double(Self.maximumValue) else {
                        throw CubeFileError("Line \(lineNumber) of the LUT has a value that isn't a usable number.")
                    }
                    return value
                }
            }

            guard let initial = first.first, isLetter(initial), !isNotANumber(first) else {
                for value in try numbers(words[...], count: 3) { table.append(Float(value)) }
                continue
            }
            switch String(decoding: first, as: UTF8.self).uppercased() {
            case "TITLE":
                let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespaces)
                    .dropFirst("TITLE".count)
                title = text.trimmingCharacters(in: CharacterSet(charactersIn: "\" \t"))
            case "LUT_3D_SIZE":
                guard size == nil else { throw CubeFileError("The file holds more than one 3D table.") }
                let value = try numbers(words.dropFirst(), count: 1)[0]
                guard let whole = Int(exactly: value), Self.sizes.contains(whole) else { throw Self.badSize }
                size = whole
            case "LUT_1D_SIZE":
                hasCurve = true
            case "DOMAIN_MIN":
                let v = try numbers(words.dropFirst(), count: 3)
                low = SIMD3(v[0], v[1], v[2])
            case "DOMAIN_MAX":
                let v = try numbers(words.dropFirst(), count: 3)
                high = SIMD3(v[0], v[1], v[2])
            case "LUT_3D_INPUT_RANGE":      // how DaVinci Resolve writes the domain
                let v = try numbers(words.dropFirst(), count: 2)
                low = SIMD3(repeating: v[0])
                high = SIMD3(repeating: v[1])
            case "LUT_1D_INPUT_RANGE":
                break                       // belongs to a 1D table, which is refused below
            case let word:
                // Some of these change what the numbers mean, so ignoring one could give wrong colours.
                throw CubeFileError("Line \(lineNumber) of the LUT has the unknown entry \(word.prefix(40)).")
            }
        }

        if hasCurve {
            throw CubeFileError(size == nil
                ? "This is a 1D LUT. Only 3D LUTs work here."
                : "This file combines a 1D and a 3D table. Export it as a plain 3D LUT.")
        }
        guard let size else { throw CubeFileError("This isn't a 3D LUT: LUT_3D_SIZE is missing.") }
        let rows = table.count / 3, expected = size * size * size
        guard rows == expected else {
            throw CubeFileError("The LUT has \(rows) colours but should have \(expected).")
        }
        guard (0..<3).allSatisfy({ high[$0] > low[$0] }) else {
            throw CubeFileError("The LUT's input range is empty.")
        }
        self.title = title.flatMap { $0.isEmpty ? nil : $0 }
        self.size = size
        self.table = table
        domainMin = low
        domainMax = high
    }

    // MARK: Writing

    /// Reads back to exactly the same table.
    public func text() -> String {
        var out = ""
        if let title {
            let oneLine = title.map { $0.isNewline || $0 == "\"" ? " " : String($0) }.joined()
            out += "TITLE \"\(oneLine)\"\n"
        }
        out += "LUT_3D_SIZE \(size)\n"
        out += "DOMAIN_MIN \(domainMin.x) \(domainMin.y) \(domainMin.z)\n"
        out += "DOMAIN_MAX \(domainMax.x) \(domainMax.y) \(domainMax.z)\n"
        for i in stride(from: 0, to: table.count, by: 3) {
            out += "\(table[i]) \(table[i + 1]) \(table[i + 2])\n"
        }
        return out
    }

    // MARK: Looking up

    /// Tetrahedral interpolation, the reference for the shader. Input outside the domain is held at its edge.
    public func sample(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
        let input = SIMD3(r, g, b)
        var cell = SIMD3<Int>.zero, f = SIMD3<Double>.zero
        for i in 0..<3 {
            let unit = (input[i] - domainMin[i]) / (domainMax[i] - domainMin[i])
            let position = (unit > 0 ? min(unit, 1) : 0) * Double(size - 1)     // also turns NaN into 0
            cell[i] = min(Int(position), size - 2)
            f[i] = position - Double(cell[i])
        }
        func corner(_ dr: Int, _ dg: Int, _ db: Int) -> SIMD3<Double> {
            let index = 3 * (cell.x + dr + size * (cell.y + dg + size * (cell.z + db)))
            return SIMD3(Double(table[index]), Double(table[index + 1]), Double(table[index + 2]))
        }
        // Walk from the near corner to the far one, along the axis with the largest fraction first.
        let near = corner(0, 0, 0), far = corner(1, 1, 1)
        func blend(_ high: Double, _ mid: Double, _ low: Double,
                   _ first: SIMD3<Double>, _ second: SIMD3<Double>) -> (Double, Double, Double) {
            let start = near * (1 - high) + first * (high - mid)
            let v = start + second * (mid - low) + far * low
            return (v.x, v.y, v.z)
        }
        if f.x >= f.y {
            if f.y >= f.z { return blend(f.x, f.y, f.z, corner(1, 0, 0), corner(1, 1, 0)) }
            if f.x >= f.z { return blend(f.x, f.z, f.y, corner(1, 0, 0), corner(1, 0, 1)) }
            return blend(f.z, f.x, f.y, corner(0, 0, 1), corner(1, 0, 1))
        }
        if f.x >= f.z { return blend(f.y, f.x, f.z, corner(0, 1, 0), corner(1, 1, 0)) }
        if f.y >= f.z { return blend(f.y, f.z, f.x, corner(0, 1, 0), corner(0, 1, 1)) }
        return blend(f.z, f.y, f.x, corner(0, 0, 1), corner(0, 1, 1))
    }

    private static let badSize = CubeFileError("The LUT's size must be between 2 and 65 points a side.")
}

private func isLetter(_ byte: UInt8) -> Bool { (65...90).contains(byte & 0xDF) }

/// `nan` and `inf` start with a letter but sit where a number belongs.
private func isNotANumber(_ word: ArraySlice<UInt8>) -> Bool {
    ["nan", "inf", "infinity"].contains(String(decoding: word, as: UTF8.self).lowercased())
}
