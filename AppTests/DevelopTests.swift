import CamCore
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import Metal
import Testing
@testable import ProCam

private struct Missing: Error {}

private let width = 320, height = 200

/// Linear Rec.2020 for one pixel: a ramp to the right, more blue further down, brighter than white at the end.
private func light(_ x: Int, _ y: Int) -> (Double, Double, Double) {
    let v = 1.6 * Double(x) / Double(width - 1)
    return (v, v * 0.8, v * Double(y) / Double(height - 1))
}

private func photo() throws -> any MTLTexture {
    var pixels: [SIMD4<Float16>] = []
    for y in 0..<height { for x in 0..<width {
        let v = light(x, y)
        pixels.append(SIMD4(Float16(v.0), Float16(v.1), Float16(v.2), 1))
    } }
    let shape = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
    shape.usage = [.shaderRead, .shaderWrite, .renderTarget]
    shape.storageMode = .shared
    guard let texture = GPU.device.makeTexture(descriptor: shape) else { throw Missing() }
    texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels,
                    bytesPerRow: width * MemoryLayout<SIMD4<Float16>>.stride)
    return texture
}

private func renderer() -> DevelopRenderer {
    DevelopRenderer(cube: CubeRenderer(files: LUTFiles(folders: .temporary())), film: FilmEngine.makeRenderer(.finish))
}

/// The 10-bit pixels of a finished picture, row by row, without the unused bytes at the end of each row.
private func codes(_ picture: CVPixelBuffer) throws -> [UInt32] {
    CVPixelBufferLockBaseAddress(picture, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
    let base = try #require(CVPixelBufferGetBaseAddress(picture)), bytesPerRow = CVPixelBufferGetBytesPerRow(picture)
    return (0..<CVPixelBufferGetHeight(picture)).flatMap { y in
        (0..<CVPixelBufferGetWidth(picture)).map { x in base.loadUnaligned(fromByteOffset: y * bytesPerRow + x * 4, as: UInt32.self) }
    }
}

private func channels(_ code: UInt32) -> (Double, Double, Double) {
    (Double(code >> 20 & 1023), Double(code >> 10 & 1023), Double(code & 1023))
}

private func sidecar(look: Look? = nil) -> PhotoSidecar {
    PhotoSidecar(fileName: "P0001_1530_24mm.dng", mode: .bayer12, stop: .mm24, takenAt: Date(timeIntervalSince1970: 1_798_300_000),
                 width: 4032, height: 3024, requested: ExposureRequest(),
                 frame: FrameInfo(ptsSeconds: 1, lens: .wide24, iso: 200, shutterSeconds: 0.02, aperture: 1.5, infoIsFromFrame: true),
                 wasExposureChanged: false, whiteBalance: .init(request: .auto, kelvin: 5600, tint: 0), look: look, seed: 7,
                 wantsFinished: true, appBuild: "0.1.0 (1)", phoneModel: "iPhone19,2", iosVersion: "27.3.0")
}

private func filmLook() throws -> Look {
    let url = try #require(Bundle.main.url(forResource: "looks", withExtension: "json"))
    return try #require(try LookCatalog(data: Data(contentsOf: url)).looks.first { $0.id == "film.portrait400.print83" })
}

@Test func theNormalViewMatchesTheMathsInEveryStrip() throws {
    // 64 rows leave a shorter strip at the end.
    let picture = try renderer().picture(from: photo(), look: nil, seed: 1, stop: DevelopStop(), stripRows: 64)
    #expect(CVPixelBufferGetWidth(picture) == width && CVPixelBufferGetHeight(picture) == height)
    let pixels = try codes(picture)
    func code(_ linear: Double) -> Double {
        let v = min(max(linear, 0), 1)
        return 1023 * (v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055)
    }
    for y in stride(from: 0, to: height, by: 3) {
        for x in stride(from: 0, to: width, by: 7) {
            let wanted = normalViewUnclamped(p3: Gamut.rec2020ToP3(light(x, y))), got = channels(pixels[y * width + x])
            let error = max(abs(got.0 - code(wanted.0)), abs(got.1 - code(wanted.1)), abs(got.2 - code(wanted.2)))
            guard error <= 1.5 else {
                Issue.record("\(x), \(y): \(got), expected \(wanted)")
                return
            }
        }
    }
}

@Test(.timeLimit(.minutes(3))) func theSameSeedGivesTheSamePhoto() throws {
    let renderer = renderer(), look = try filmLook(), photo = try photo()
    let first = try codes(renderer.picture(from: photo, look: look, seed: 7, stop: DevelopStop()))
    let second = try codes(renderer.picture(from: photo, look: look, seed: 7, stop: DevelopStop()))
    #expect(first == second)
    #expect(Set(first).count > 100)
    #if canImport(FilmEngineC)
    #expect(try codes(renderer.picture(from: photo, look: look, seed: 8, stop: DevelopStop())) != first)
    #endif
}

@Test func aStoppedPhotoEndsBeforeTheNextStrip() throws {
    let stop = DevelopStop()
    stop.stop()
    #expect(throws: DevelopStopped.self) { try renderer().picture(from: photo(), look: nil, seed: 1, stop: stop) }
}

@Test func coreImageAndMetalAgreeAboutTheTop() throws {
    let context = DevelopRAW.makeContext()
    // Red above, green below. Core Image counts from the bottom.
    let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 20, width: 60, height: 20))
    let green = CIImage(color: CIColor(red: 0, green: 1, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 60, height: 20))
    let texture = try DevelopRAW.texture(red.composited(over: green), context: context, storage: .shared)
    #expect(texture.width == 60 && texture.height == 40)
    let upright = try renderer().picture(from: texture, look: nil, seed: 1, stop: DevelopStop())
    let top = channels(try codes(upright)[30])
    #expect(top.0 > top.1)
    // A phone held upright: the file says to turn it a quarter clockwise, so the top goes to the right.
    let turned = try DevelopFile.image(upright, orientation: .right, context: context)
    #expect(turned.width == 40 && turned.height == 60)
    let pixels = try #require(turned.dataProvider?.data as Data?)
    let middle = 30 * turned.bytesPerRow
    #expect(pixels[middle + 38 * 4] > pixels[middle + 38 * 4 + 1])
    #expect(pixels[middle + 2 * 4] < pixels[middle + 2 * 4 + 1])
}

@Test(arguments: [FinishedPhotoFormat.heic, .jpeg]) func theFileKnowsHowItWasTaken(format: FinishedPhotoFormat) throws {
    let picture = try renderer().picture(from: photo(), look: nil, seed: 1, stop: DevelopStop())
    let raw: [String: Any] = [
        kCGImagePropertyExifDictionary as String: [
            kCGImagePropertyExifDateTimeOriginal as String: "2026:12:26 15:30:00",
            kCGImagePropertyExifFNumber as String: 1.48,
            kCGImagePropertyExifLensModel as String: "back camera 6.8mm",
            kCGImagePropertyExifFocalLength as String: 6.8,
        ],
        kCGImagePropertyTIFFDictionary as String: [kCGImagePropertyTIFFModel as String: "iPhone 18 Pro"],
        kCGImagePropertyGPSDictionary as String: [kCGImagePropertyGPSLatitude as String: 52.5],
    ]
    var look = try filmLook()
    look.name = "Portrait 400"
    let properties = DevelopFile.properties(from: raw, sidecar: sidecar(look: look))
    let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).develop")
    defer { try? FileManager.default.removeItem(at: url) }
    try DevelopFile.write(picture, orientation: .right, properties: properties, as: format, to: url, context: DevelopRAW.makeContext())

    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    #expect(CGImageSourceGetType(source) as String? == (format == .heic ? "public.heic" : "public.jpeg"))
    let saved = DevelopFile.properties(of: url)
    #expect(saved[kCGImagePropertyPixelWidth as String] as? Int == height && saved[kCGImagePropertyPixelHeight as String] as? Int == width)
    #expect(saved[kCGImagePropertyOrientation as String] as? Int ?? 1 == 1)
    #expect(saved[kCGImagePropertyProfileName as String] as? String == "Display P3")
    #expect(saved[kCGImagePropertyDepth as String] as? Int == (format == .heic ? 10 : 8))
    #expect(saved[kCGImagePropertyGPSDictionary as String] == nil)
    let exif = try #require(saved[kCGImagePropertyExifDictionary as String] as? [String: Any])
    #expect(exif[kCGImagePropertyExifDateTimeOriginal as String] as? String == "2026:12:26 15:30:00")
    #expect(exif[kCGImagePropertyExifLensModel as String] as? String == "back camera 6.8mm")
    let aperture = try #require(exif[kCGImagePropertyExifFNumber as String] as? Double)
    let shutter = try #require(exif[kCGImagePropertyExifExposureTime as String] as? Double)
    #expect(abs(aperture - 1.48) < 0.01)
    // Not in the RAW file, so it comes from the sidecar.
    #expect(abs(shutter - 0.02) < 0.001)
    #expect(exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int] == [200])
    let tiff = try #require(saved[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
    #expect(tiff[kCGImagePropertyTIFFModel as String] as? String == "iPhone 18 Pro")
    #expect(tiff[kCGImagePropertyTIFFImageDescription as String] as? String == "Portrait 400")
}

@Test func anExportIsCroppedAlongTheLongSide() throws {
    let context = DevelopRAW.makeContext()
    for (framing, wanted) in [(FramingGuide.r239, (400, 166)), (.r1x1, (300, 300)), (.none, (400, 300))] {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 400, 300, kCVPixelFormatType_32BGRA, [:] as CFDictionary, &made)
        let picture = try #require(made)
        let flat = try DevelopFile.image(picture, orientation: .up, framing: framing, context: context)
        #expect(flat.width == wanted.0 && flat.height == wanted.1, "\(framing): \(flat.width) x \(flat.height)")
        // A photo taken upright is turned after the crop.
        let turned = try DevelopFile.image(picture, orientation: .right, framing: framing, context: context)
        #expect(turned.width == wanted.1 && turned.height == wanted.0, "\(framing): \(turned.width) x \(turned.height)")
    }
}

// MARK: A RAW file

/// The smallest DNG with a Bayer pattern: 512 x 384 of one grey, white at 4095, held upright (orientation 6).
/// `baselineStops` is what the camera says it held back to protect the highlights.
private func dng(grey: UInt16, baselineStops: UInt32) -> Data {
    let width = 512, height = 384
    func bytes(_ values: [UInt16]) -> [UInt8] { values.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8($0 >> 8)] } }
    func bytes(_ values: [UInt32]) -> [UInt8] {
        values.flatMap { value in (0..<4).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
    }
    func text(_ string: String) -> [UInt8] { Array(string.utf8) + [0] }
    // XYZ to linear sRGB in ten-thousandths: the camera sees exactly those colors.
    let matrix: [Int32] = [32405, -15371, -4985, -9693, 18760, 416, 556, -2040, 10572]
    // Tag, type (1 byte, 2 text, 3 short, 4 long, 5 rational, 10 signed rational), count, data.
    var tags: [(UInt16, UInt16, Int, [UInt8])] = [
        (254, 4, 1, bytes([UInt32(0)])), (256, 4, 1, bytes([UInt32(width)])), (257, 4, 1, bytes([UInt32(height)])),
        (258, 3, 1, bytes([UInt16(16)])), (259, 3, 1, bytes([UInt16(1)])), (262, 3, 1, bytes([UInt16(32803)])),
        (271, 2, 7, text("ProCam")), (272, 2, 5, text("Test")), (273, 4, 1, []), (274, 3, 1, bytes([UInt16(6)])),
        (277, 3, 1, bytes([UInt16(1)])), (278, 4, 1, bytes([UInt32(height)])), (279, 4, 1, bytes([UInt32(width * height * 2)])),
        (284, 3, 1, bytes([UInt16(1)])), (33421, 3, 2, bytes([UInt16(2), 2])), (33422, 1, 4, [0, 1, 1, 2]),
        (50706, 1, 4, [1, 4, 0, 0]), (50707, 1, 4, [1, 1, 0, 0]), (50708, 2, 12, text("ProCam Test")),
        (50714, 3, 1, bytes([UInt16(0)])), (50717, 3, 1, bytes([UInt16(4095)])),
        (50721, 10, 9, bytes(matrix.flatMap { [UInt32(bitPattern: $0), 10000] })),
        (50728, 5, 3, bytes([UInt32(1), 1, 1, 1, 1, 1])),
        (50730, 10, 1, bytes([baselineStops, 1])), (50778, 3, 1, bytes([UInt16(21)])),
    ]
    let start = 8 + 2 + tags.count * 12 + 4
    var extra: [UInt8] = []
    let extraBytes = tags.reduce(0) { $0 + ($1.3.count > 4 ? ($1.3.count + 1) / 2 * 2 : 0) }
    if let strip = tags.firstIndex(where: { $0.0 == 273 }) { tags[strip].3 = bytes([UInt32(start + extraBytes)]) }
    var file: [UInt8] = [0x49, 0x49, 42, 0, 8, 0, 0, 0] + bytes([UInt16(tags.count)])
    for (tag, type, count, data) in tags {
        file += bytes([tag, type]) + bytes([UInt32(count)])
        if data.count > 4 {
            file += bytes([UInt32(start + extra.count)])
            extra += data
            if extra.count % 2 == 1 { extra.append(0) }
        } else {
            file += data + [UInt8](repeating: 0, count: 4 - data.count)
        }
    }
    file += [0, 0, 0, 0]
    file += extra
    file += bytes([UInt16](repeating: grey, count: width * height))
    return Data(file)
}

private func dngFile(grey: UInt16, baselineStops: UInt32 = 0) throws -> URL {
    let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).dng")
    try dng(grey: grey, baselineStops: baselineStops).write(to: url)
    return url
}

/// False if this Simulator has no RAW decoder. The phone's own files are checked on the phone.
private func canDecodeRAW() -> Bool {
    guard let url = try? dngFile(grey: 737) else { return false }
    defer { try? FileManager.default.removeItem(at: url) }
    return CIRAWFilter(imageURL: url)?.outputImage != nil
}

@Test(.enabled("needs iOS's RAW decoder") { canDecodeRAW() }, .timeLimit(.minutes(3)))
func aRAWFileBecomesAnUprightPhoto() throws {
    let dark = try dngFile(grey: 368), bright = try dngFile(grey: 736)
    let output = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).develop")
    defer { for url in [dark, bright, output] { try? FileManager.default.removeItem(at: url) } }

    // Straight light: twice the number is one stop.
    let low = try DevelopRAW.card(in: dark, mode: .bayer12), high = try DevelopRAW.card(in: bright, mode: .bayer12)
    #expect(abs(low.stops(to: high) - 1) < 0.1, "\(low), \(high)")
    #expect(abs(high.red / high.green - 1) < 0.05 && abs(high.blue / high.green - 1) < 0.05, "\(high)")

    let developer = PhotoDeveloper(files: LUTFiles(folders: .temporary()))
    let job = DevelopJob(raw: bright, sidecar: sidecar(look: try filmLook()))
    let preview = try developer.preview(job, longSide: 256, stop: DevelopStop())
    #expect(preview.width < preview.height && preview.height <= 257)
    try developer.write(job, isHalfSize: false, as: .heic, to: output, stop: DevelopStop())
    let saved = DevelopFile.properties(of: output)
    let size = (saved[kCGImagePropertyPixelWidth as String] as? Int ?? 0, saved[kCGImagePropertyPixelHeight as String] as? Int ?? 0)
    // A decoder may leave out a few pixels at the edge.
    #expect(abs(size.0 - 384) <= 16 && abs(size.1 - 512) <= 16, "\(size)")
    try developer.write(job, isHalfSize: true, as: .heic, to: output, stop: DevelopStop())
    #expect(abs((DevelopFile.properties(of: output)[kCGImagePropertyPixelWidth as String] as? Int ?? 0) - 192) <= 8)
}

/// From deep shadow to three times white, twice the light in the file must stay twice the light for the film.
@Test(.enabled("needs iOS's RAW decoder") { canDecodeRAW() }, .timeLimit(.minutes(3)))
func shadowsAndHighlightsReachTheFilmUntouched() throws {
    // Two stops held back, so that white is at a quarter of the numbers.
    let greys: [UInt16] = [12, 46, 184, 736, 1472, 3000]
    let files = try greys.map { try dngFile(grey: $0, baselineStops: 2) }
    defer { for file in files { try? FileManager.default.removeItem(at: file) } }
    func light(_ range: Float) throws -> [Double] {
        try files.map { try DevelopRAW.card(in: $0, mode: .bayer12, highlightRange: range).green }
    }
    let lights = try light(DevelopRAW.highlightRange)
    // If this fails, the numbers of the other settings show which one is straight.
    let all = "\(lights), range 1: \(try light(1)), range 0: \(try light(0))"
    let middle = lights[2] / Double(greys[2])       // 184 of 1024 is middle grey
    for (grey, light) in zip(greys, lights) {
        #expect(abs(log2(max(light, 1e-6) / (Double(grey) * middle))) < 0.15, "\(grey): \(all)")
    }
}
