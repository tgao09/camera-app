import CamCore
import Foundation
import Testing

@Test func theBarKeepsItsOrder() throws {
    var bar = LookBar(["a", "b", "a"])
    #expect(bar.ids == ["a", "b"])
    bar.add("c")
    bar.add("b")
    bar.add("a2", after: "a")
    bar.add("d", after: "gone")
    #expect(bar.ids == ["a", "a2", "b", "c", "d"])
    bar.remove("a2")
    #expect(bar.ids == ["a", "b", "c", "d"] && !bar.contains("a2"))
    #expect(try JSONDecoder().decode(LookBar.self, from: JSONEncoder().encode(bar)) == bar)
    #expect(String(decoding: try JSONEncoder().encode(LookBar(["a"])), as: UTF8.self) == #"["a"]"#)
}

@Test func aLookIsDraggedToAnotherPlace() {
    func moved(_ from: [Int], to target: Int, shown: [String] = ["a", "b", "c", "d"]) -> [String] {
        var bar = LookBar(["a", "b", "c", "d"])
        bar.move(shown, from: from, to: target)
        return bar.ids
    }
    #expect(moved([0], to: 4) == ["b", "c", "d", "a"])
    #expect(moved([3], to: 0) == ["d", "a", "b", "c"])
    #expect(moved([0], to: 2) == ["b", "a", "c", "d"])
    #expect(moved([1], to: 1) == ["a", "b", "c", "d"] && moved([1], to: 2) == ["a", "b", "c", "d"])
    #expect(moved([0, 2], to: 4) == ["b", "d", "a", "c"])
    // "b" isn't there right now. It isn't lost.
    #expect(moved([2], to: 0, shown: ["a", "c", "d"]) == ["d", "a", "c", "b"])
    #expect(moved([9], to: 99) == ["a", "b", "c", "d"])
}

@Test func theBarFindsItsLooks() {
    let all = ["a", "b", "c"].map { Look(id: $0, name: $0, kind: .cube(file: "\($0).cube", input: .appleLog2)) }
    #expect(LookBar(["c", "gone", "a"]).looks(from: all).map(\.id) == ["c", "a"])
}

@Test func swatchesShowTheLook() throws {
    let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../../App/Resources/LUTs").standardizedFileURL
    func swatch(_ name: String) throws -> [UInt8] {
        let cube = try CubeFile(data: Data(contentsOf: folder.appending(path: "\(name).cube")))
        return LookSwatch.pixels(cube, input: .appleLog2)
    }
    func field(_ pixels: [UInt8], _ column: Int, _ row: Int) -> [Int] {
        pixels[((row * LookSwatch.columns + column) * 4)...].prefix(3).map(Int.init)
    }
    let normal = try swatch("neutral709"), mono = try swatch("film.mono400"), slide = try swatch("film.slide50")
    #expect(normal.count == LookSwatch.columns * LookSwatch.rows * 4)
    // Bright at the top, gray is gray, red is red.
    let gray = field(normal, 5, 6), red = field(normal, 4, 6)
    #expect(field(normal, 5, 0)[1] > gray[1] && gray[1] > field(normal, 5, 15)[1])
    #expect((gray.max() ?? 0) - (gray.min() ?? 0) <= 3)
    #expect(red[0] > 2 * red[1])
    let monoRed = field(mono, 4, 6)
    #expect((monoRed.max() ?? 0) - (monoRed.min() ?? 0) <= 12)
    #expect(slide != normal && slide != mono)
}
