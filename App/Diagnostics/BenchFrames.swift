import CamCore
import CoreMedia
import CoreVideo
import Foundation
import Synchronization

/// Counts the frames of the camera and writes down what they carry.
/// Everything happens on the media queue, so it only looks and never keeps a frame.
final class BenchFrames: FrameConsumer {
    struct Kind: Sendable {
        var count = 0
        var withExif = 0
        var first: (width: Int, height: Int, pixelFormat: String)?
        var colour = ""
        var firstPTS: Double?
        var lastPTS = 0.0
    }

    struct RAWFrame: Sendable {
        var attachments: [String: String]
        var missing: [String]
    }

    private struct State {
        var kinds: [FrameKind: Kind] = [:]
        var newest: FrameInfo?
        var raw: RAWFrame?
        var packing: BayerPacking?
    }
    private let state = Mutex(State())

    func consume(_ frame: CameraFrame) {
        let needs = state.withLock { state in
            var kind = state.kinds[frame.kind] ?? Kind()
            if kind.first == nil {
                kind.first = (CVPixelBufferGetWidth(frame.pixelBuffer), CVPixelBufferGetHeight(frame.pixelBuffer),
                              FormatCatalog.fourCharacters(CVPixelBufferGetPixelFormatType(frame.pixelBuffer)))
                kind.colour = "\(frame.colour.transfer.rawValue) \(frame.colour.primaries.rawValue) \(frame.colour.matrix.rawValue)"
                    + (frame.colour.isFullRange ? " full range" : " video range")
                kind.firstPTS = frame.info.ptsSeconds
            }
            kind.count += 1
            if frame.info.infoIsFromFrame { kind.withExif += 1 }
            kind.lastPTS = frame.info.ptsSeconds
            state.kinds[frame.kind] = kind
            state.newest = frame.info
            // A black or blown frame can't tell how it is packed. Asking 5 times a second costs nothing.
            return (raw: frame.kind == .bayer12 && state.raw == nil,
                    packing: frame.kind == .bayer12 && state.packing == nil && kind.count % 5 == 1)
        }
        if needs.raw {
            let raw = RAWFrame(attachments: Self.attachments(of: frame.pixelBuffer),
                               missing: BayerFrameValues(of: frame.pixelBuffer).missing)
            state.withLock { $0.raw = raw }
        }
        if needs.packing, let packing = BayerPacking.detect(in: frame.pixelBuffer) { state.withLock { $0.packing = packing } }
    }

    func kind(_ kind: FrameKind) -> Kind { state.withLock { $0.kinds[kind] ?? Kind() } }
    var newest: FrameInfo? { state.withLock { $0.newest } }
    var raw: RAWFrame? { state.withLock { $0.raw } }
    var packing: BayerPacking? { state.withLock { $0.packing } }
    var kinds: [FrameKind] { state.withLock { Array($0.kinds.keys) } }

    /// Every attachment of a frame as a short text.
    static func attachments(of buffer: CVPixelBuffer) -> [String: String] {
        var all: [String: String] = [:]
        for mode in [CVAttachmentMode.shouldPropagate, .shouldNotPropagate] {
            guard let found = CVBufferCopyAttachments(buffer, mode) as? [String: Any] else { continue }
            for (key, value) in found { all[key] = describe(value) }
        }
        return all
    }

    private static func describe(_ value: Any) -> String {
        if let data = value as? Data {
            // The color matrix is nine floats.
            guard data.count % 4 == 0, data.count <= 64 else { return "\(data.count) bytes" }
            return data.withUnsafeBytes { bytes in
                stride(from: 0, to: data.count, by: 4)
                    .map { String(format: "%.5g", Double(bytes.loadUnaligned(fromByteOffset: $0, as: Float.self))) }
                    .joined(separator: " ")
            }
        }
        return String("\(value)".prefix(200))
    }
}
