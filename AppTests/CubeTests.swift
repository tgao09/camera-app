import CamCore
import Foundation
import Metal
import Testing
@testable import ProCam

private struct Missing: Error {}

/// 32 x 32 is 1,024 colors, and a power of two, so that sampling hits the middle of each pixel exactly.
private let side = 32

private func texture(_ format: MTLPixelFormat, width: Int = side, height: Int = side,
                     usage: MTLTextureUsage = .shaderRead) throws -> any MTLTexture {
    let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
    shape.usage = usage
    shape.storageMode = .shared
    guard let made = GPU.device.makeTexture(descriptor: shape) else { throw Missing() }
    return made
}

private func read(_ texture: any MTLTexture) -> [SIMD4<Float16>] {
    var values = [SIMD4<Float16>](repeating: .zero, count: texture.width * texture.height)
    texture.getBytes(&values, bytesPerRow: texture.width * 8,
                     from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
    return values
}

/// A LUT without any symmetry, so a swapped axis or channel shows up. Its domain isn't 0...1 either.
private func wildCube() throws -> CubeFile {
    let plain = try CubeFile(title: "Wild", size: 17) { r, g, b in
        (0.1 + 0.8 * r * r, 0.05 + 0.6 * g + 0.3 * b * r, 0.9 - 0.7 * b + 0.1 * g)
    }
    let text = plain.text().replacingOccurrences(of: "DOMAIN_MIN 0.0 0.0 0.0", with: "DOMAIN_MIN 0.05 0.0 0.1")
    return try CubeFile(data: Data(text.utf8))
}

private func folders(with cube: CubeFile) throws -> AppFolders {
    let folders = AppFolders.temporary()
    try Data(cube.text().utf8).write(to: folders.importedLUTs().appending(path: "wild.cube"))
    return folders
}

private func look(_ input: CubeInput, strength: Double = 1) -> Look {
    Look(id: "cube.wild", name: "Wild", kind: .cube(file: "wild.cube", input: input), strength: strength)
}

/// Linear P3 as the screen shows it, in 10-bit steps.
private func shown(_ linear: Double) -> Double {
    let v = min(max(linear, 0), 1)
    return (v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055) * 1023
}

private func compare(_ got: SIMD4<Float16>, _ wanted: (Double, Double, Double), _ what: String) -> Bool {
    let isNear = abs(shown(Double(got.x)) - shown(wanted.0)) <= 1 && abs(shown(Double(got.y)) - shown(wanted.1)) <= 1
        && abs(shown(Double(got.z)) - shown(wanted.2)) <= 1
    if !isNear { Issue.record("\(what): \(got), expected \(wanted)") }
    return isNear
}

private let photoColour = FrameColour(transfer: .sRGB, primaries: .displayP3, matrix: .bt601, isFullRange: true, bitDepth: 10)

@Test(arguments: [(FrameColour.appleLog2, CubeInput.appleLog2, 1.0), (.appleLog2, .appleLog, 1), (.appleLog2, .rec709, 1),
                  (.appleLog2, .appleLog2, 0.4), (photoColour, .appleLog2, 1), (photoColour, .rec709, 0.7)])
func liveLUTMatchesTheMaths(colour: FrameColour, input: CubeInput, strength: Double) throws {
    let cube = try wildCube()
    let renderer = CubeRenderer(files: LUTFiles(folders: try folders(with: cube)))
    let look = look(input, strength: strength)
    var random = SplitMix(state: 22)
    var pixels: [(y: UInt16, cb: UInt16, cr: UInt16)] = []
    for _ in 0..<side * side {
        pixels.append((UInt16.random(in: 100...900, using: &random), UInt16.random(in: 400...620, using: &random),
                       UInt16.random(in: 400...620, using: &random)))
    }
    let luma = try texture(.r16Unorm), chroma = try texture(.rg16Unorm)
    let output = try texture(.rgba16Float, usage: [.shaderRead, .shaderWrite])
    let all = MTLRegionMake2D(0, 0, side, side)
    luma.replace(region: all, mipmapLevel: 0, withBytes: pixels.map { $0.y << 6 }, bytesPerRow: side * 2)
    chroma.replace(region: all, mipmapLevel: 0, withBytes: pixels.flatMap { [$0.cb << 6, $0.cr << 6] }, bytesPerRow: side * 4)

    let commandBuffer = try #require(GPU.previewQueue.makeCommandBuffer())
    #expect(throws: LookBusy.self) {
        try renderer.encodeLive(commandBuffer, luma: luma, chroma: chroma, output: output, frameIndex: 0)
    }
    try renderer.prepareLive(width: side, height: side, look: look, colour: colour)
    try renderer.encodeLive(commandBuffer, luma: luma, chroma: chroma, output: output, frameIndex: 0)
    commandBuffer.commit()
    commandBuffer.waitUntilCompleted()
    #expect(commandBuffer.error == nil)

    for (pixel, got) in zip(pixels, read(output)) {
        let (y, cb, cr) = (Double(pixel.y), Double(pixel.cb), Double(pixel.cr))
        let wanted = CubeLook.apply(cube, input: input, strength: strength, rec2020: colour.linearRec2020(y: y, cb: cb, cr: cr),
                                    log2Code: colour == .appleLog2 ? colour.nonlinearRGB(y: y, cb: cb, cr: cr) : nil)
        guard compare(got, wanted, "\(pixel)") else { break }
    }
}

@Test func aPhotoInStripsMatchesTheMaths() throws {
    let cube = try wildCube()
    let renderer = CubeRenderer(files: LUTFiles(folders: try folders(with: cube)))
    var random = SplitMix(state: 5)
    let pixels = (0..<side * side).map { _ in
        SIMD4<Float16>(Float16(Float.random(in: 0...1.5, using: &random)), Float16(Float.random(in: 0...1.5, using: &random)),
                       Float16(Float.random(in: 0...1.5, using: &random)), 1)
    }
    let input = try texture(.rgba16Float)
    input.replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0, withBytes: pixels, bytesPerRow: side * 8)
    var got: [SIMD4<Float16>] = []
    for rows in [0..<20, 20..<side] {
        let strip = try texture(.rgba16Float, height: rows.count, usage: [.shaderRead, .shaderWrite])
        try renderer.renderStill(input: input, look: look(.appleLog), rows: rows, output: strip, seed: 1)
        got += read(strip)
    }
    for (pixel, got) in zip(pixels, got) {
        let light = (Double(pixel.x), Double(pixel.y), Double(pixel.z))
        guard compare(got, CubeLook.apply(cube, input: .appleLog, strength: 1, rec2020: light), "\(pixel)") else { break }
    }
    #expect(throws: CubeError.badSize) {
        try renderer.renderStill(input: input, look: look(.appleLog), rows: 0..<10, output: texture(.rgba16Float), seed: 1)
    }
}

@Test func theShippedLUTIsInTheApp() throws {
    let files = LUTFiles(folders: .temporary())
    #expect(try files.cube("bundle:neutral709.cube").title == "Neutral 709")
    #expect(throws: LUTFileMissing.self) { try files.cube("bundle:nothing.cube") }
    #expect(throws: LUTFileMissing.self) { try files.cube("../../settings.json") }
}

/// The same numbers on every run.
private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
