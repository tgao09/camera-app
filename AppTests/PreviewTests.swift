import CamCore
import CoreMedia
import CoreVideo
import Metal
import SwiftUI
import Synchronization
import Testing
import UIKit
@testable import ProCam

private struct Missing: Error { let what: String }

/// One point is three pixels, and one pixel of the picture is one pixel of the fake frame.
private let fullArea = PreviewArea(size: CGSize(width: 640, height: 360), scale: 3)

private struct RGB: Equatable, CustomStringConvertible {
    var r: Int, g: Int, b: Int
    var description: String { "(\(r), \(g), \(b))" }

    init(_ r: Int, _ g: Int, _ b: Int) { (self.r, self.g, self.b) = (r, g, b) }
    init(_ colour: SIMD4<Float>) {
        self.init(Int((colour.x * 1023).rounded()), Int((colour.y * 1023).rounded()), Int((colour.z * 1023).rounded()))
    }
    func isNear(_ other: RGB, by codes: Int = 2) -> Bool {
        abs(r - other.r) <= codes && abs(g - other.g) <= codes && abs(b - other.b) <= codes
    }
}

/// The 10-bit values of a rendered picture.
private struct Picture {
    let width: Int, height: Int
    private let values: [UInt32]

    init(_ texture: any MTLTexture) {
        width = texture.width
        height = texture.height
        var values = [UInt32](repeating: 0, count: width * height)
        texture.getBytes(&values, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        self.values = values
    }
    func at(_ x: Int, _ y: Int) -> RGB {
        let value = Int(values[y * width + x])      // blue is in the lowest bits
        return RGB(value >> 20 & 1023, value >> 10 & 1023, value & 1023)
    }
    func middle(_ rect: PixelRect) -> RGB { at(rect.x + rect.width / 2, rect.y + rect.height / 2) }
    /// Every pixel of the patch, without its edge, where the chroma of the neighbours mixes in.
    func all(_ rect: PixelRect) -> [RGB] {
        (rect.y + 4..<rect.y + rect.height - 4).flatMap { y in
            (rect.x + 4..<rect.x + rect.width - 4).map { x in at(x, y) }
        }
    }
}

/// What the normal view has to show, in Swift.
private func normalView(_ colour: FrameColour, _ pixel: FakePattern.Pixel) -> RGB {
    let linear = colour.linearRec2020(y: Double(pixel.y), cb: Double(pixel.cb), cr: Double(pixel.cr))
    let p3 = Gamut.rec2020ToP3(linear)
    let luma = 0.2290 * p3.0 + 0.6917 * p3.1 + 0.0793 * p3.2
    let scale = luma > 0.6 ? viewShoulder(luma) / luma : 1
    func shown(_ value: Double) -> Int {
        let v = min(max(value * scale, 0), 1)
        return Int(((v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055) * 1023).rounded())
    }
    return RGB(shown(p3.0), shown(p3.1), shown(p3.2))
}

private func fakeFrame(iso: Double = 100) async throws -> CameraFrame {
    let camera = FakeCamera()
    let collector = FrameCollector(limit: 1)
    await camera.set(exposure: ExposureRequest(iso: .manual(iso)))
    await camera.setConsumers([collector])
    await camera.start()
    let frames = try await within { try await collector.frames() }
    await camera.stop()
    return try #require(frames.first)
}

/// A frame of one color, 16 x 16.
private func plainFrame(_ pixel: FakePattern.Pixel, colour: FrameColour, kind: FrameKind = .photoPreview,
                        depth: Int? = nil) throws -> CameraFrame {
    let is8Bit = (depth ?? colour.bitDepth) == 8
    let format = is8Bit ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
    let attributes: [CFString: Any] = [kCVPixelBufferMetalCompatibilityKey: true,
                                       kCVPixelBufferIOSurfacePropertiesKey: [String: String]()]
    var made: CVPixelBuffer?
    CVPixelBufferCreate(kCFAllocatorDefault, 16, 16, format, attributes as CFDictionary, &made)
    guard let buffer = made else { throw Missing(what: "pixel buffer") }
    CVPixelBufferLockBaseAddress(buffer, [])
    for plane in 0..<2 {
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { throw Missing(what: "plane") }
        let values = plane == 0 ? [pixel.y] : [pixel.cb, pixel.cr]
        for y in 0..<CVPixelBufferGetHeightOfPlane(buffer, plane) {
            let row = base + y * CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
            for index in 0..<16 {
                let value = values[index % values.count]
                if is8Bit {
                    row.storeBytes(of: UInt8(value), toByteOffset: index, as: UInt8.self)
                } else {
                    row.storeBytes(of: value << 6, toByteOffset: index * 2, as: UInt16.self)
                }
            }
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])
    var description: CMVideoFormatDescription?
    CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                                 formatDescriptionOut: &description)
    var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 24), presentationTimeStamp: .zero,
                                    decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    guard let description else { throw Missing(what: "format description") }
    CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: buffer,
                                             formatDescription: description, sampleTiming: &timing,
                                             sampleBufferOut: &sample)
    guard let sample else { throw Missing(what: "sample buffer") }
    let info = FrameInfo(ptsSeconds: 0, lens: .wide24, iso: 100, shutterSeconds: 0.02, aperture: 1.48,
                         infoIsFromFrame: true)
    return CameraFrame(sampleBuffer: sample, pixelBuffer: buffer, kind: kind, colour: colour, info: info)
}

private func render(_ frame: CameraFrame, _ settings: PreviewSettings, area: PreviewArea = fullArea,
                    on renderer: PreviewRenderer = PreviewRenderer()) throws -> Picture {
    renderer.update(settings)
    return Picture(try #require(renderer.renderOffscreen(frame, area: area)))
}

// MARK: Color

@Test func normalViewMatchesTheMaths() async throws {
    let picture = try render(try await fakeFrame(), PreviewSettings(calibration: nil))
    #expect(picture.middle(FakePattern.grey).isNear(normalView(.appleLog2, FakePattern.greyPixel)))
    #expect(picture.middle(FakePattern.red).isNear(normalView(.appleLog2, FakePattern.redPixel)))
    // The ramp covers the whole curve and the shoulder.
    let pattern = FakePattern(iso: 100, calibration: .builtIn(.wide24))
    for x in stride(from: 1, to: FakePattern.width, by: 97) {
        let expected = normalView(.appleLog2, pattern.pixel(x: x, y: 100))
        #expect(picture.at(x, 100).isNear(expected), "at \(x): \(picture.at(x, 100)), expected \(expected)")
    }
}

/// Colors that aren't cut off at 0 or 1, so swapped rows and columns of a matrix show up.
@Test func mildColoursMatchTheMaths() throws {
    let area = PreviewArea(size: CGSize(width: 16, height: 16), scale: 1)
    let colours = [FrameColour.appleLog2, .untagged,
                   FrameColour(transfer: .rec709, primaries: .rec709, matrix: .bt709, isFullRange: true, bitDepth: 8)]
    for colour in colours {
        let unit = UInt16(colour.bitDepth == 8 ? 1 : 4)
        for (cb, cr) in [(118, 142), (140, 116), (112, 124)] as [(UInt16, UInt16)] {
            let pixel = FakePattern.Pixel(y: 120 * unit, cb: cb * unit, cr: cr * unit)
            let picture = try render(plainFrame(pixel, colour: colour), PreviewSettings(), area: area)
            let expected = normalView(colour, pixel)
            #expect(picture.at(8, 8).isNear(expected), "\(colour) \(pixel): \(picture.at(8, 8)), expected \(expected)")
        }
    }
}

/// The tags of a frame may be missing, but its buffer still says how deep it is.
@Test func anUntaggedDeepFrameIsReadAsTenBits() throws {
    let area = PreviewArea(size: CGSize(width: 16, height: 16), scale: 1)
    let pixel = FakePattern.Pixel(y: 480, cb: 480, cr: 560)
    let picture = try render(plainFrame(pixel, colour: .untagged, depth: 10), PreviewSettings(), area: area)
    var deep = FrameColour.untagged
    deep.bitDepth = 10
    #expect(picture.at(8, 8).isNear(normalView(deep, pixel)))
}

@Test func everyCurveMatchesLinearRec2020() throws {
    let library = try GPU.device.makeDefaultLibrary(bundle: .main)
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = library.makeFunction(name: "previewVertex")
    descriptor.fragmentFunction = library.makeFunction(name: "previewLinearFragment")
    descriptor.colorAttachments[0].pixelFormat = .rgba32Float
    let pipeline = try GPU.device.makeRenderPipelineState(descriptor: descriptor)
    let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: 4, height: 4, mipmapped: false)
    shape.usage = .renderTarget
    shape.storageMode = .shared
    let target = try #require(GPU.device.makeTexture(descriptor: shape))
    let cache = try #require(PreviewTextures.makeCache())

    let colours = [
        FrameColour.appleLog2, .untagged,
        FrameColour(transfer: .rec709, primaries: .rec709, matrix: .bt709, isFullRange: true, bitDepth: 8),
        FrameColour(transfer: .hlg, primaries: .rec2020, matrix: .bt2020, isFullRange: false, bitDepth: 10),
    ]
    for colour in colours {
        let unit = UInt16(colour.bitDepth == 8 ? 1 : 4)
        for level in [30, 90, 150, 200] as [UInt16] {
            let pixel = FakePattern.Pixel(y: level * unit, cb: 120 * unit, cr: 138 * unit)
            let frame = try plainFrame(pixel, colour: colour)
            let textures = try #require(PreviewTextures(frame, cache: cache))
            var uniforms = PreviewUniforms(frame: frame, settings: PreviewSettings(), clipISO: 100, scale: 1,
                                           turn: .homeRight)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            let commandBuffer = try #require(GPU.previewQueue.makeCommandBuffer())
            let encoder = try #require(commandBuffer.makeRenderCommandEncoder(descriptor: pass))
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<PreviewUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PreviewUniforms>.stride, index: 0)
            encoder.setFragmentTexture(textures.luma, index: 0)
            encoder.setFragmentTexture(textures.chroma, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()

            var values = [SIMD4<Float>](repeating: .zero, count: 16)
            target.getBytes(&values, bytesPerRow: 64, from: MTLRegionMake2D(0, 0, 4, 4), mipmapLevel: 0)
            let expected = colour.linearRec2020(y: Double(pixel.y), cb: Double(pixel.cb), cr: Double(pixel.cr))
            #expect(abs(Double(values[5].x) - expected.0) < 0.01, "\(colour) at \(level)")
            #expect(abs(Double(values[5].y) - expected.1) < 0.01, "\(colour) at \(level)")
            #expect(abs(Double(values[5].z) - expected.2) < 0.01, "\(colour) at \(level)")
        }
    }
}

// MARK: Overlays

@Test(arguments: [100.0, 800.0]) func zebrasMarkOnlyWhatClips(iso: Double) async throws {
    let settings = PreviewSettings(calibration: .builtIn(.wide24))
    let picture = try render(try await fakeFrame(iso: iso), settings)
    let red = RGB(PreviewPalette.redStripe), amber = RGB(PreviewPalette.amberStripe)

    let clip = picture.all(FakePattern.clip), near = picture.all(FakePattern.nearClip)
    let redShare = Double(clip.count { $0.isNear(red) }) / Double(clip.count)
    let amberShare = Double(near.count { $0.isNear(amber) }) / Double(near.count)
    #expect(abs(redShare - 8.0 / 16) < 0.03)
    #expect(abs(amberShare - 3.0 / 16) < 0.03)
    #expect(!clip.contains { $0.isNear(amber) })
    #expect(!near.contains { $0.isNear(red) })
    let grey = normalView(.appleLog2, FakePattern.greyPixel)
    #expect(picture.all(FakePattern.grey).allSatisfy { $0.isNear(grey) })
}

@Test func falseColourPutsEveryPatchInItsBand() async throws {
    let settings = PreviewSettings(calibration: .builtIn(.wide24), showsFalseColour: true)
    let picture = try render(try await fakeFrame(), settings)
    #expect(picture.middle(FakePattern.clip).isNear(RGB(PreviewPalette.clipped)))
    #expect(picture.middle(FakePattern.nearClip).isNear(RGB(PreviewPalette.nearlyClipped)))
    #expect(picture.middle(FakePattern.grey).isNear(RGB(PreviewPalette.middleGrey)))
    // The ramp again, with the limits of the spec in stops.
    func onRamp(_ stops: Double) -> RGB {
        picture.at(Int((AppleLog.encode(0.18 * exp2(stops)) * Double(FakePattern.width - 1)).rounded()), 100)
    }
    #expect(onRamp(-6.5).isNear(RGB(PreviewPalette.noise)))
    #expect(onRamp(-5).isNear(RGB(PreviewPalette.deepShadow)))
    #expect(onRamp(1).isNear(RGB(PreviewPalette.lightSkin)))
    for stops in [-3, 0.5, 2] {
        let pixel = onRamp(stops)
        #expect(pixel.r == pixel.g && pixel.g == pixel.b, "at \(stops) stops: \(pixel)")
    }
}

@Test func photoFramesWarnFrom253() throws {
    let area = PreviewArea(size: CGSize(width: 64, height: 64), scale: 1)
    let settings = PreviewSettings(calibration: .builtIn(.wide24))
    let red = RGB(PreviewPalette.redStripe)
    for (level, clips) in [(252, false), (253, true)] as [(UInt16, Bool)] {
        let frame = try plainFrame(.init(y: level, cb: 128, cr: 128), colour: .untagged)
        let picture = try render(frame, settings, area: area)
        #expect(picture.all(PixelRect(x: 0, y: 0, width: 64, height: 64)).contains { $0.isNear(red) } == clips)
    }
}

@Test func theLowerISODecidesWhileItChanges() {
    var recent = RecentISO()
    func info(_ iso: Double, lens: Lens = .wide24, exact: Bool = true) -> FrameInfo {
        FrameInfo(ptsSeconds: 0, lens: lens, iso: iso, shutterSeconds: 0.02, aperture: 1.48, infoIsFromFrame: exact)
    }
    #expect(recent.lowest(adding: info(100)) == 100)
    #expect(recent.lowest(adding: info(800)) == 100)
    #expect(recent.lowest(adding: info(800)) == 800)
    #expect(recent.lowest(adding: info(3200, lens: .tele100)) == 3200)
    #expect(recent.lowest(adding: info(6400, lens: .tele100, exact: false)) == 3200)
    #expect(recent.lowest(adding: info(6400, lens: .tele100, exact: false)) == 3200)
}

// MARK: Place

@Test func pictureKeepsItsShapeAndTurns() async throws {
    let frame = try await fakeFrame()
    let settings = PreviewSettings(calibration: nil)
    // Wider than the picture: black bars left and right, 60 pixels each.
    let wide = PreviewArea(size: CGSize(width: 680, height: 360), scale: 3)
    let picture = try render(frame, settings, area: wide)
    #expect(picture.at(30, 540) == RGB(0, 0, 0))
    #expect(picture.at(FakePattern.width + 90, 540) == RGB(0, 0, 0))
    let red = normalView(.appleLog2, FakePattern.redPixel)
    let place = (x: FakePattern.red.x + 150, y: FakePattern.red.y + 150)
    #expect(picture.at(60 + place.x, place.y).isNear(red))

    var turned = fullArea
    turned.turn = .homeLeft
    let other = try render(frame, settings, area: turned)
    #expect(other.at(FakePattern.width - 1 - place.x, FakePattern.height - 1 - place.y).isNear(red))

    // Upright, the top left of the sensor is at the top right.
    let tall = PreviewArea(size: CGSize(width: 360, height: 640), scale: 3, turn: .upright)
    #expect(tall.pictureRect(frame: CGSize(width: FakePattern.width, height: FakePattern.height)) == CGRect(x: 0, y: 0, width: 360, height: 640))
    #expect(try render(frame, settings, area: tall).at(FakePattern.height - 1 - place.y, place.x).isNear(red))
}

@Test func fitIsCentred() {
    let phone = CGSize(width: 874, height: 402)
    let plain = PreviewFit.rect(frame: CGSize(width: 1920, height: 1440), in: phone, scale: 3)
    #expect(plain == CGRect(x: 169, y: 0, width: 536, height: 402))
    let wide = PreviewFit.rect(frame: CGSize(width: 3840, height: 1607), in: phone, scale: 3)
    #expect(wide.width == 874)
    #expect(abs(wide.width / wide.height - 2.39) < 0.01)
    #expect(abs(wide.midY - 201) < 0.4)
    #expect(PreviewFit.rect(frame: .zero, in: phone, scale: 3) == .zero)
}

// MARK: Looks

/// Fills the picture with one linear color.
private final class PlainLook: LookRendering {
    struct Broken: Error {}
    enum Mood { case works, busy, breaksWhilePreparing, breaksWhileDrawing }
    private struct State {
        var mood: Mood
        var prepared: [Look] = []
        var width = 0
    }
    private let state: Mutex<State>
    init(_ mood: Mood = .works) { state = Mutex(State(mood: mood)) }
    var prepared: [Look] { state.withLock { $0.prepared } }
    var width: Int { state.withLock { $0.width } }
    func become(_ mood: Mood) { state.withLock { $0.mood = mood } }

    func prepareLive(width: Int, height: Int, look: Look, colour: FrameColour) throws {
        try state.withLock {
            if $0.mood == .breaksWhilePreparing { throw Broken() }
            $0.prepared.append(look)
            $0.width = width
        }
    }
    func encodeLive(_ commandBuffer: any MTLCommandBuffer, luma: any MTLTexture, chroma: any MTLTexture,
                    output: any MTLTexture, frameIndex: Int) throws {
        switch state.withLock({ $0.mood }) {
        case .busy: throw LookBusy()
        case .breaksWhileDrawing: throw Broken()
        case .works, .breaksWhilePreparing: break
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = output
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 1, blue: 0, alpha: 1)
        commandBuffer.makeRenderCommandEncoder(descriptor: pass)?.endEncoding()
    }
    func renderStill(input: any MTLTexture, look: Look, rows: Range<Int>, output: any MTLTexture, seed: UInt32) throws {}
}

private let testLook = Look(id: "cube.test", name: "Test", kind: .cube(file: "test.cube", input: .appleLog2))
private let green = RGB(0, 1023, 0)

@MainActor @Test func aLookReplacesTheNormalViewButNotTheZebras() async throws {
    let look = PlainLook()
    let renderer = PreviewRenderer()
    renderer.setLookRenderers(cube: look, film: nil)
    renderer.update(PreviewSettings(look: testLook, calibration: .builtIn(.wide24)))
    let frame = try await fakeFrame()
    // The first frames come back empty while the look gets ready.
    var texture: (any MTLTexture)?
    try await eventually {
        texture = renderer.renderOffscreen(frame, area: fullArea)
        return texture.map { Picture($0).middle(FakePattern.grey) == green } ?? false
    }
    let picture = Picture(try #require(texture))
    #expect(picture.all(FakePattern.clip).contains { $0.isNear(RGB(PreviewPalette.redStripe)) })
    #expect(look.prepared == [testLook])
    #expect(look.width == 1920)

    renderer.setThermal(.serious)
    _ = renderer.renderOffscreen(frame, area: fullArea)
    try await eventually { look.width == 960 }
}

@MainActor @Test func aBusyLookKeepsThePictureThenGivesWay() async throws {
    let look = PlainLook(.busy)
    let renderer = PreviewRenderer()
    renderer.setLookRenderers(cube: look, film: nil)
    renderer.update(PreviewSettings(look: testLook, calibration: nil))
    let frame = try await fakeFrame()
    #expect(renderer.renderOffscreen(frame, area: fullArea) == nil)
    try await Task.sleep(for: .milliseconds(600))
    let texture = try #require(renderer.renderOffscreen(frame, area: fullArea))
    #expect(Picture(texture).middle(FakePattern.grey).isNear(normalView(.appleLog2, FakePattern.greyPixel)))
    look.become(.works)
    try await eventually {
        renderer.renderOffscreen(frame, area: fullArea).map { Picture($0).middle(FakePattern.grey) == green } ?? false
    }
}

@MainActor @Test(arguments: [true, false]) func aBrokenLookShowsTheNormalViewAndSaysSoOnce(whilePreparing: Bool) async throws {
    let look = PlainLook(whilePreparing ? .breaksWhilePreparing : .breaksWhileDrawing)
    let renderer = PreviewRenderer()
    let box = ProblemBox()
    renderer.attach(PreviewSurface(layer: CAMetalLayer(), area: fullArea, notify: { event in
        if case .problem(let text) = event { box.add(text) }
    }))
    renderer.setLookRenderers(cube: look, film: nil)
    renderer.update(PreviewSettings(look: testLook, calibration: nil))
    let frame = try await fakeFrame()
    let normal = normalView(.appleLog2, FakePattern.greyPixel)
    try await eventually {
        renderer.renderOffscreen(frame, area: fullArea).map { Picture($0).middle(FakePattern.grey).isNear(normal) } ?? false
    }
    for _ in 0..<3 { _ = renderer.renderOffscreen(frame, area: fullArea) }
    #expect(box.texts.count == 1)
}

private final class ProblemBox: Sendable {
    private let list = Mutex<[String]>([])
    var texts: [String] { list.withLock { $0 } }
    func add(_ text: String) { list.withLock { $0.append(text) } }
}

// MARK: On the screen

@MainActor private final class RectBox { var rect = CGRect.zero }

@MainActor @Test func theViewDrawsFramesAndTellsWhereThePictureIs() async throws {
    let model = AppModel(environment: .fake())
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let place = RectBox()
    window.rootViewController = UIHostingController(rootView: CameraView(model: model) { place.rect = $0 }.ignoresSafeArea())
    window.isHidden = false
    defer { window.isHidden = true }
    model.sceneChanged(to: .active)
    try await eventually { model.environment.preview.stats().drawn >= 3 && place.rect != .zero }
    model.sceneChanged(to: .background)
    let rect = place.rect
    #expect(abs(rect.width / rect.height - 16.0 / 9) < 0.02)
    #expect(abs(rect.midX - window.bounds.midX) < 1)
    #expect(abs(rect.midY - window.bounds.midY) < 1)
}
