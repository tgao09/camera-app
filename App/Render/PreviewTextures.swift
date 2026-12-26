import CamCore
import CoreVideo
import Metal

/// Keeps textures from a cache alive, and the cache for as long as they need it. A `CVMetalTexture` reports back to its
/// cache when it goes, and crashes if the cache is being freed on another thread at that moment.
/// `@unchecked Sendable`: nothing changes until the last owner lets go.
final class CachedTextures: @unchecked Sendable {
    private var textures: [CVMetalTexture]
    private let cache: CVMetalTextureCache

    init(_ textures: [CVMetalTexture], of cache: CVMetalTextureCache) {
        self.textures = textures
        self.cache = cache
    }

    // The textures first. Swift promises no order for the rest.
    deinit { withExtendedLifetime(cache) { textures = [] } }
}

/// The two planes of a camera frame as textures, without a copy.
/// Keep it until the GPU is done: without the `CVMetalTexture` objects iOS reuses the memory, and frames tear.
/// `@unchecked Sendable`: wraps Apple buffers and never changes.
struct PreviewTextures: @unchecked Sendable {
    let luma: any MTLTexture
    let chroma: any MTLTexture
    private let owners: CachedTextures
    private let pixelBuffer: CVPixelBuffer

    /// nil for anything but two planes of luma and chroma, such as a Bayer frame.
    init?(_ frame: CameraFrame, cache: CVMetalTextureCache) {
        let buffer = frame.pixelBuffer
        guard CVPixelBufferGetPlaneCount(buffer) == 2 else { return nil }
        let is8Bit = frame.colour.bitDepth == 8

        func plane(_ index: Int, _ format: MTLPixelFormat) -> (CVMetalTexture, any MTLTexture)? {
            var made: CVMetalTexture?
            let status = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, cache, buffer, nil, format, CVPixelBufferGetWidthOfPlane(buffer, index),
                CVPixelBufferGetHeightOfPlane(buffer, index), index, &made)
            guard status == kCVReturnSuccess, let made, let texture = CVMetalTextureGetTexture(made) else { return nil }
            return (made, texture)
        }
        guard let first = plane(0, is8Bit ? .r8Unorm : .r16Unorm),
              let second = plane(1, is8Bit ? .rg8Unorm : .rg16Unorm) else { return nil }
        luma = first.1
        chroma = second.1
        owners = CachedTextures([first.0, second.0], of: cache)
        pixelBuffer = buffer
    }

    static func makeCache() -> CVMetalTextureCache? {
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, GPU.device, nil, &cache)
        return cache
    }
}

extension CameraFrame {
    /// The buffer knows its depth for sure, tags may not. `FrameColour.untagged` says 8 bits, even for a 10-bit buffer.
    func withDepthOfItsBuffer() -> CameraFrame {
        let depth = switch CVPixelBufferGetPixelFormatType(pixelBuffer) {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
             kCVPixelFormatType_422YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr8BiPlanarFullRange,
             kCVPixelFormatType_444YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_444YpCbCr8BiPlanarFullRange: 8
        default: 10
        }
        guard depth != colour.bitDepth else { return self }
        var corrected = colour
        corrected.bitDepth = depth
        return CameraFrame(sampleBuffer: sampleBuffer, pixelBuffer: pixelBuffer, kind: kind, colour: corrected, info: info)
    }
}
