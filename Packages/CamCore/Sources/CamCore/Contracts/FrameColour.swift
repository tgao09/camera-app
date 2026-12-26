import Foundation

/// How to read a camera frame's numbers. Taken from the frame's own tags, never from the mode.
public struct FrameColour: Codable, Hashable, Sendable {
    public enum Transfer: String, Codable, Sendable { case appleLog, rec709, sRGB, hlg }
    public enum Primaries: String, Codable, Sendable { case appleWideGamut, rec2020, displayP3, rec709 }
    public enum Matrix: String, Codable, Sendable {
        case bt2020, bt709, bt601
        /// Weights of red and blue in luma.
        public var weights: (red: Double, blue: Double) {
            switch self {
            case .bt2020: (0.2627, 0.0593)
            case .bt709: (0.2126, 0.0722)
            case .bt601: (0.299, 0.114)
            }
        }
    }
    public var transfer: Transfer
    public var primaries: Primaries
    public var matrix: Matrix
    public var isFullRange: Bool
    public var bitDepth: Int            // 8 or 10
    public init(transfer: Transfer, primaries: Primaries, matrix: Matrix, isFullRange: Bool, bitDepth: Int) {
        self.transfer = transfer
        self.primaries = primaries
        self.matrix = matrix
        self.isFullRange = isFullRange
        self.bitDepth = bitDepth
    }
    public static let appleLog2 = FrameColour(transfer: .appleLog, primaries: .appleWideGamut, matrix: .bt2020,
                                              isFullRange: false, bitDepth: 10)
    /// For a frame without tags, which is logged once.
    public static let untagged = FrameColour(transfer: .sRGB, primaries: .displayP3, matrix: .bt601,
                                             isFullRange: true, bitDepth: 8)
}
