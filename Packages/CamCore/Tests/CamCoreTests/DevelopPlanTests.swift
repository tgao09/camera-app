import CamCore
import Testing

@Test func aPhotoIsCutIntoStrips() {
    #expect(DevelopPlan(width: 8064, height: 6048).strips == [0..<2048, 2048..<4096, 4096..<6048])
    #expect(DevelopPlan(width: 4032, height: 2048).strips == [0..<2048])
    #expect(DevelopPlan(width: 8, height: 2049).strips == [0..<2048, 2048..<2049])
}

@Test func developingNeedsTheMemoryOfTheSpec() {
    // The spec asks for 1.2 GB for 48 megapixels.
    let full = DevelopPlan.bytes(width: 8064, height: 6048)
    #expect(abs(full - 1_200_000_000) < 10_000_000)
    #expect(DevelopPlan.bytes(width: 4032, height: 3024) < 700_000_000)
}

@Test func thePhotoSizeFollowsTheMemory() {
    func size(_ megabytes: Int64, endings: Int = 0, hasHalf: Bool = false) -> DevelopPlan.Size {
        DevelopPlan.size(width: 8064, height: 6048, availableBytes: megabytes * 1_000_000, endings: endings, hasHalfSize: hasHalf)
    }
    #expect(size(3000) == .full && size(3000, hasHalf: true) == .full)
    #expect(size(900) == .half && size(900, hasHalf: true) == .later)
    #expect(size(600) == .later && size(600, endings: 1) == .later)
    // The memory looked fine last time too.
    #expect(size(3000, endings: 1) == .half && size(3000, endings: 1, hasHalf: true) == .full)
    #expect(size(3000, endings: 2) == .never && size(3000, endings: 2, hasHalf: true) == .never)
}
