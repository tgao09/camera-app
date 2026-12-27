import Foundation

/// Reads the size of the photo inside a DNG from the file's own directories. ImageIO's primary picture can be the
/// small preview that the app asks for, so its properties don't tell.
public enum TIFFPhotoSize {
    /// Of the largest picture in the file. nil when it isn't a TIFF or DNG, or is cut off.
    public static func largest(in file: Data) -> (Int, Int)? {
        guard let reader = Reader(file), let first = reader.long(4) else { return nil }
        var waiting = [first], seen = Set<Int>(), best: (Int, Int)?
        // A handful of directories is normal. The limit only stops a broken file.
        while let offset = waiting.popLast(), seen.count < 32 {
            guard offset > 0, seen.insert(offset).inserted, let count = reader.short(offset) else { continue }
            var width = 0, height = 0
            for index in 0..<count {
                let entry = offset + 2 + index * 12
                guard let tag = reader.short(entry), let type = reader.short(entry + 2), let values = reader.long(entry + 4) else { break }
                let value = type == 3 ? reader.short(entry + 8) : reader.long(entry + 8)
                switch tag {
                case 0x100: width = value ?? 0
                case 0x101: height = value ?? 0
                case 0x14A:         // SubIFDs: one offset, or a list of them somewhere else
                    guard let value else { continue }
                    if values == 1 { waiting.append(value) } else {
                        waiting += (0..<min(values, 16)).compactMap { reader.long(value + $0 * 4) }
                    }
                default: break
                }
            }
            if let next = reader.long(offset + 2 + count * 12) { waiting.append(next) }
            if width * height > (best.map { $0.0 * $0.1 } ?? 0) { best = (width, height) }
        }
        return best
    }

    private struct Reader {
        let data: Data
        let isLittle: Bool

        init?(_ data: Data) {
            guard data.count > 8 else { return nil }
            switch (data[data.startIndex], data[data.startIndex + 1]) {
            case (0x49, 0x49): isLittle = true
            case (0x4D, 0x4D): isLittle = false
            default: return nil
            }
            self.data = data
            guard short(2) == 42 else { return nil }
        }

        func short(_ offset: Int) -> Int? { number(offset, bytes: 2) }
        func long(_ offset: Int) -> Int? { number(offset, bytes: 4) }

        private func number(_ offset: Int, bytes: Int) -> Int? {
            guard offset >= 0, offset <= data.count - bytes else { return nil }
            let start = data.startIndex + offset
            let part = data[start..<start + bytes]
            return (isLittle ? Array(part.reversed()) : Array(part)).reduce(0) { $0 << 8 | Int($1) }
        }
    }
}
