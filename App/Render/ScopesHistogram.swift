import CamCore
import CoreVideo
import Foundation
import Metal
import Synchronization

/// The histogram of one frame, and what is needed to draw its marks.
struct HistogramReading: Sendable, Equatable {
    var histogram: CodeHistogram
    var kind: FrameKind
    var lens: Lens
    var clipISO: Double
    var gpuMilliseconds: Double
}

/// Counts the Log codes of about 12 frames a second on the GPU. Off, it does nothing at all.
/// `@unchecked Sendable`: the variables under "Queue" are only touched on `queue`, the rest is guarded by itself.
final class HistogramCounter: FrameConsumer, @unchecked Sendable {
    static let perSecond = 12.0

    private struct State {
        var isEnabled = false
        var isBusy = false          // one frame at a time, so a slow GPU leaves frames out and never piles them up
        var pacer = FramePacer(perSecond: HistogramCounter.perSecond)
        var recentISO = RecentISO()
    }

    /// What the GPU reads and writes, kept until it is done.
    /// `@unchecked Sendable`: one owner at a time. The queue fills it, then only the completion handler reads it.
    private struct Held: @unchecked Sendable {
        let textures: PreviewTextures
        let bins: any MTLBuffer
    }

    private enum Problem: LocalizedError {
        case setup(String), frame
        var errorDescription: String? {
            switch self {
            case .setup(let what): "The GPU gave no \(what)."
            case .frame: "The frame can't become a texture."
            }
        }
    }

    /// The newest result. nil until the first one.
    let readings = Broadcaster<HistogramReading?>(nil)
    private let state = Mutex(State())

    // MARK: Queue

    private let queue = DispatchQueue(label: "procam.scopes", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private var pipeline: (any MTLComputePipelineState)?
    private var cache: CVMetalTextureCache?
    private var bins: (any MTLBuffer)?
    private var framesCounted = 0
    private var hasReported = false
    private var gpuTimes: [Double] = []     // milliseconds of the first 60 frames, for the log

    func setEnabled(_ isEnabled: Bool) { state.withLock { $0.isEnabled = isEnabled } }

    func consume(_ frame: CameraFrame) {
        guard frame.kind != .bayer12 else { return }
        let clipISO: Double? = state.withLock { state in
            // Also while it is off or busy, or the lower clip point of a change could be missed.
            let clipISO = state.recentISO.lowest(adding: frame.info)
            guard state.isEnabled, !state.isBusy, state.pacer.takes(frame.info.ptsSeconds) else { return nil }
            state.isBusy = true
            return clipISO
        }
        guard let clipISO else { return }
        queue.async {
            do {
                try self.count(frame.withDepthOfItsBuffer(), clipISO: clipISO)
            } catch {
                self.report(error)
                self.state.withLock { $0.isBusy = false }
            }
        }
    }

    /// Either throws or hands the frame to the GPU, whose completion handler then ends it.
    private func count(_ frame: CameraFrame, clipISO: Double) throws {
        let pipeline = try preparedPipeline()
        if cache == nil { cache = PreviewTextures.makeCache() }
        guard let cache else { throw Problem.setup("texture cache") }
        framesCounted += 1
        if framesCounted.isMultiple(of: 60) { CVMetalTextureCacheFlush(cache, 0) }
        guard let textures = PreviewTextures(frame, cache: cache) else { throw Problem.frame }

        let length = 3 * CodeHistogram.binCount * MemoryLayout<UInt32>.stride
        if bins == nil { bins = GPU.device.makeBuffer(length: length, options: .storageModeShared) }
        guard let bins else { throw Problem.setup("memory") }
        memset(bins.contents(), 0, length)

        guard let commandBuffer = GPU.previewQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder() else { throw Problem.setup("command buffer") }
        var decode = FrameDecode(frame.colour)
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(textures.luma, index: 0)
        encoder.setTexture(textures.chroma, index: 1)
        encoder.setBytes(&decode, length: MemoryLayout<FrameDecode>.stride, index: 0)
        encoder.setBuffer(bins, offset: 0, index: 1)
        // 16 x 16 threads with 8 x 8 samples each, 4 pixels apart. The shader needs exactly this shape.
        let side = 16 * 8 * 4
        encoder.dispatchThreadgroups(MTLSize(width: (textures.luma.width + side - 1) / side,
                                             height: (textures.luma.height + side - 1) / side, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()

        let held = Held(textures: textures, bins: bins)
        let kind = frame.kind, lens = frame.info.lens
        commandBuffer.addCompletedHandler { [weak self] done in
            withExtendedLifetime(held.textures) {}
            let milliseconds = (done.gpuEndTime - done.gpuStartTime) * 1000
            if let error = done.error {
                self?.readings.send(nil)        // an old histogram would look like a new one
                self?.queue.async { [weak self] in self?.report(error) }
            } else {
                let size = 3 * CodeHistogram.binCount
                let first = held.bins.contents().bindMemory(to: UInt32.self, capacity: size)
                let counts = Array(UnsafeBufferPointer(start: first, count: size))
                if let histogram = CodeHistogram(counts: counts) {
                    self?.readings.send(HistogramReading(histogram: histogram, kind: kind, lens: lens, clipISO: clipISO,
                                                         gpuMilliseconds: milliseconds))
                }
                self?.note(milliseconds)
            }
            // Last, because from here on the next frame may use the same memory.
            self?.state.withLock { $0.isBusy = false }
        }
        commandBuffer.commit()
    }

    private func preparedPipeline() throws -> any MTLComputePipelineState {
        if let pipeline { return pipeline }
        let library = try GPU.device.makeDefaultLibrary(bundle: .main)
        guard let function = library.makeFunction(name: "scopesHistogram") else { throw Problem.setup("histogram shader") }
        let made = try GPU.device.makeComputePipelineState(function: function)
        guard made.maxTotalThreadsPerThreadgroup >= 256 else { throw Problem.setup("room for 256 threads") }
        pipeline = made
        return made
    }

    /// On `queue`, and only once, because it could happen 12 times a second.
    private func report(_ error: any Error) {
        guard !hasReported else { return }
        hasReported = true
        Log.error(.preview, "No histogram", ["error": error.localizedDescription])
    }

    /// Puts the GPU time into the log once, because the spec allows 1.5 ms and only the phone can tell.
    private func note(_ milliseconds: Double) {
        queue.async {
            guard self.gpuTimes.count < 60 else { return }
            self.gpuTimes.append(milliseconds)
            guard self.gpuTimes.count == 60 else { return }
            Log.info(.preview, "Histogram GPU time", ["averageMilliseconds": self.gpuTimes.reduce(0, +) / 60,
                                                      "highestMilliseconds": self.gpuTimes.max() ?? 0])
        }
    }
}
