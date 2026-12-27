import CamCore
import Foundation
import Testing

/// A little-endian TIFF: directory 0 is a 1024x768 preview, and its SubIFD is the photo.
private func dng() -> Data {
    var data = Data([0x49, 0x49, 42, 0, 8, 0, 0, 0])
    func put(_ value: Int, _ bytes: Int) { for index in 0..<bytes { data.append(UInt8(value >> (8 * index) & 0xFF)) } }
    func entry(_ tag: Int, _ type: Int, _ value: Int) { put(tag, 2); put(type, 2); put(1, 4); put(value, 4) }
    put(3, 2)
    entry(0x100, 4, 1024); entry(0x101, 4, 768); entry(0x14A, 4, 50)
    put(0, 4)
    put(2, 2)               // at 50
    entry(0x100, 4, 8064); entry(0x101, 3, 6048)
    put(0, 4)
    return data
}

@Test func theLargestPictureOfADNGCounts() {
    #expect(TIFFPhotoSize.largest(in: dng()).map { [$0.0, $0.1] } == [8064, 6048])
    #expect(TIFFPhotoSize.largest(in: Data([0xFF, 0xD8, 1, 2, 3, 4, 5, 6, 7, 8])) == nil)
    // Cut off anywhere, it gives an answer or nil, and never crashes.
    for length in 0..<dng().count { _ = TIFFPhotoSize.largest(in: dng().prefix(length)) }
}

@Test func fileTimesHoldEveryRateExactly() {
    #expect(FrameRate.fps24.mediaTimeScale(recommended: 600) == 24_000)
    #expect(FrameRate(frames: 24_000, seconds: 1001).mediaTimeScale(recommended: 0) == 24_000)
    #expect(FrameRate(frames: 30_000, seconds: 1001).mediaTimeScale(recommended: 600) == 30_000)
    #expect(FrameRate(frames: 25).mediaTimeScale(recommended: 90_000) == 90_000)
}

@Test func lightProResIsTheDefault() {
    #expect(FormatChoice.standardMode(.log2).codec == .proRes422LT)
    #expect(BenchRules.codecs(for: .proRes422LT) == ["apcs"])
}
