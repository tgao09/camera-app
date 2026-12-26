import Foundation

/// How one RAW photo is rendered: its size in pixels, and the strips it is cut into so that it fits into memory.
public struct DevelopPlan: Hashable, Sendable {
    /// Rows in a strip. 2,048 rows of 48 megapixels take 132 MB.
    public static let stripRows = 2048
    /// What the RAW decoder, the film engine and the file writer need on top of our own pictures. *Verify on phone.*
    public static let reserve: Int64 = 480_000_000

    public let width: Int
    public let height: Int
    public let strips: [Range<Int>]

    public init(width: Int, height: Int, stripRows: Int = DevelopPlan.stripRows) {
        self.width = width
        self.height = height
        strips = stride(from: 0, to: height, by: stripRows).map { $0 ..< min($0 + stripRows, height) }
    }

    /// The photo and one strip with 8 bytes a pixel, and the finished picture with 4.
    public static func bytes(width: Int, height: Int) -> Int64 {
        Int64(width) * Int64(height * 12 + min(height, stripRows) * 8) + reserve
    }

    public enum Size: Hashable, Sendable {
        case full
        /// Half the width and height. A full-size pass comes later.
        case half
        /// Nothing, or nothing better, can be made right now.
        case later
        /// iOS ended the app twice. Only a person may ask again.
        case never
    }

    /// `endings` counts how often the app was ended in the middle of this photo: most likely it had used too much memory,
    /// and starting over at every launch would end it every time.
    public static func size(width: Int, height: Int, availableBytes: Int64, endings: Int, hasHalfSize: Bool) -> Size {
        if endings > 1 { return .never }
        // After one end the small picture comes first, and once that is safe the full size gets another try.
        if endings == 0 || hasHalfSize, availableBytes >= bytes(width: width, height: height) { return .full }
        if hasHalfSize || availableBytes < bytes(width: width / 2, height: height / 2) { return .later }
        return .half
    }
}
