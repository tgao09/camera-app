import CamCore
import CoreVideo
import Foundation
import Testing
@testable import ProCam

// That every patch gets its false color is in PreviewTests: `falseColourPutsEveryPatchInItsBand`.

private func fakeFrame() async throws -> CameraFrame {
    let camera = FakeCamera()
    let collector = FrameCollector(limit: 1)
    await camera.setConsumers([collector])
    await camera.start()
    let frames = try await within { try await collector.frames() }
    await camera.stop()
    return try #require(frames.first)
}

/// The next result that isn't nil.
private func nextReading(of counter: HistogramCounter, after frame: CameraFrame) async throws -> HistogramReading {
    let readings = counter.readings.stream()
    counter.consume(frame)
    return try await within {
        for await reading in readings { if let reading { return reading } }
        throw TimedOut()
    }
}

/// The same count in Swift, from the values in the frame's memory.
private func reference(_ buffer: CVPixelBuffer) throws -> CodeHistogram {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
    let chroma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1))
    let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
    let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
    var counts = [UInt32](repeating: 0, count: 3 * CodeHistogram.binCount)
    for y in stride(from: 0, to: CVPixelBufferGetHeight(buffer), by: 4) {
        for x in stride(from: 0, to: CVPixelBufferGetWidth(buffer), by: 4) {
            func value(_ plane: UnsafeMutableRawPointer, _ offset: Int) -> Double {
                Double(plane.load(fromByteOffset: offset, as: UInt16.self) >> 6)
            }
            let chromaAt = y / 2 * chromaStride + x / 2 * 4
            let code = rgbCode(y: value(luma, y * lumaStride + x * 2), cb: value(chroma, chromaAt),
                               cr: value(chroma, chromaAt + 2))
            for (channel, code) in [code.r, code.g, code.b].enumerated() {
                counts[channel * CodeHistogram.binCount + CodeHistogram.bin(ofCode: code)] += 1
            }
        }
    }
    return try #require(CodeHistogram(counts: counts))
}

@Test func theHistogramMatchesTheMaths() async throws {
    let frame = try await fakeFrame()
    let counter = HistogramCounter()
    counter.setEnabled(true)
    let reading = try await nextReading(of: counter, after: frame)
    let expected = try reference(frame.pixelBuffer)
    // Every fourth pixel of every fourth row is counted once in each channel.
    let pixels = UInt32(FakePattern.width / 4 * FakePattern.height / 4)
    for (counted, wanted) in [(reading.histogram.red, expected.red), (reading.histogram.green, expected.green),
                              (reading.histogram.blue, expected.blue)] {
        #expect(counted.reduce(0, +) == pixels)
        #expect(counted == wanted)
    }
    #expect(reading.kind == .log2YCbCr && reading.lens == .wide24 && reading.clipISO == frame.info.iso)
}

@Test func thePeaksOfThePatchesAreAtTheirStops() async throws {
    let frame = try await fakeFrame()
    let counter = HistogramCounter()
    counter.setEnabled(true)
    let histogram = try await nextReading(of: counter, after: frame).histogram

    // Each patch is 300 x 300, so about 75 x 75 of its pixels are counted. The ramp adds a little everywhere.
    let clipCode = LensCalibration.builtIn(.wide24).green.code(iso: frame.info.iso)
    for code in [AppleLog.encode(0.18), clipCode] {
        let bin = CodeHistogram.bin(ofCode: AppleLog.code(fromLuma10: AppleLog.lumaCode10(code)))
        for channel in [histogram.red, histogram.green, histogram.blue] {
            #expect(channel[bin] >= 75 * 75)
            #expect(channel[bin - 2] < 1000 && channel[bin + 2] < 1000)
        }
        let columns = StopAxis.columns(histogram.green)
        let column = Int(StopAxis.position(ofStops: StopAxis.stops(ofCode: code)) * Double(StopAxis.columnCount))
        let near = columns[(column - 1)...(column + 1)].reduce(0, +)
        #expect(near > 75 * 75 * 0.9)
    }
    // The red patch is at the top in red only.
    #expect(histogram.red[254...].reduce(0, +) >= histogram.green[254...].reduce(0, +) + 70 * 70)
}

/// A frame of a finished picture is turned into Log 2 codes, so that its light lands at the same stops.
@Test func otherFramesAreCountedAsLog2() async throws {
    let source = try await fakeFrame()
    let colour = FrameColour(transfer: .appleLog, primaries: .rec2020, matrix: .bt2020, isFullRange: false, bitDepth: 10)
    let frame = CameraFrame(sampleBuffer: source.sampleBuffer, pixelBuffer: source.pixelBuffer, kind: .photoPreview,
                            colour: colour, info: source.info)
    let counter = HistogramCounter()
    counter.setEnabled(true)
    let reading = try await nextReading(of: counter, after: frame)
    #expect(reading.kind == .photoPreview)
    // Grey is grey in every set of primaries.
    let bin = CodeHistogram.bin(ofCode: AppleLog.encode(0.18))
    for channel in [reading.histogram.red, reading.histogram.green, reading.histogram.blue] {
        #expect(channel[(bin - 1)...(bin + 1)].reduce(0, +) >= 75 * 75)
    }
}

/// The texture cache used to be freed while the GPU's completion handler still gave textures back to it.
@Test func aCounterMayGoWhileItsFrameIsStillInUse() async throws {
    let frame = try await fakeFrame()
    for _ in 0..<40 {
        let counter = HistogramCounter()
        counter.setEnabled(true)
        _ = try await nextReading(of: counter, after: frame)
    }
}

@MainActor @Test func theHistogramOnlyRunsWhileItIsOn() async throws {
    let model = AppModel(environment: .fake())
    model.sceneChanged(to: .active)
    defer { model.sceneChanged(to: .background) }
    try await eventually { model.camera.snapshot.phase == .running }
    try await Task.sleep(for: .milliseconds(300))
    #expect(model.scopes.histogram == nil)
    model.scopes.showsHistogram = true
    try await eventually { model.scopes.histogram != nil }
    model.scopes.showsHistogram = false
    try await Task.sleep(for: .milliseconds(300))
    #expect(model.scopes.histogram == nil)
}

@MainActor @Test func theScopesStayAsTheyWere() async throws {
    let folders = AppFolders.temporary()
    let first = AppModel(environment: .fake(folders: folders))
    #expect(!first.scopes.showsFalseColour && !first.scopes.showsHistogram && !first.scopes.showsGrid)
    first.scopes.showsZebras = false
    first.scopes.showsFalseColour = true
    first.scopes.showsHistogram = true
    first.scopes.showsGrid = true
    #expect(first.previewSettings.showsFalseColour)
    await first.environment.settings.flush()
    let second = AppModel(environment: .fake(folders: folders))
    #expect(second.scopes.showsFalseColour && second.scopes.showsHistogram && second.scopes.showsGrid)
}
