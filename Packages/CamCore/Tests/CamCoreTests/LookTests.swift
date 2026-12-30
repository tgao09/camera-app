import Foundation
import Testing
@testable import CamCore

private func cube(_ text: String) throws -> CubeFile { try CubeFile(data: Data(text.utf8)) }

/// The message of the refusal, or "" when the file was accepted.
private func refusal(_ text: String) -> String {
    do { _ = try cube(text); return "" } catch { return error.localizedDescription }
}

private let corners = "0 0 0\n1 0 0\n0 1 0\n1 1 0\n0 0 1\n1 0 1\n0 1 1\n1 1 1\n"

@Test func cubeReadsAFile() throws {
    let plain = try cube("LUT_3D_SIZE 2\n" + corners)
    #expect(plain.title == nil && plain.size == 2 && plain.table.count == 24)
    #expect(plain.table[3...5] == [1, 0, 0])        // red changes fastest

    let text = "\u{FEFF}# made by hand\nTITLE \"Day # 250\"\n\n  LUT_3D_SIZE\t2  # points\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 1.0 2.0 1e0\n"
        + corners.replacingOccurrences(of: " ", with: "   ") + "\n# the end"
    let rich = try cube(text)
    #expect(rich.title == "Day # 250" && rich.table == plain.table && rich.domainMax == SIMD3(1, 2, 1))
    #expect(try cube(text.replacingOccurrences(of: "\n", with: "\r\n")) == rich)
    #expect(try cube("title x\nlut_3d_size 2\n" + corners).title == "x")
    #expect(try cube("LUT_3D_SIZE 2\nLUT_3D_INPUT_RANGE -1 3\n" + corners).domainMin == SIMD3(-1, -1, -1))

    // An old title with a Latin-1 letter isn't valid UTF-8.
    let latin = Data("TITLE \"Caf".utf8) + [0xE9] + Data("\"\nLUT_3D_SIZE 2\n".utf8) + Data(corners.utf8)
    #expect(try CubeFile(data: latin).table == plain.table)
}

@Test func cubeRefusesBadFilesWithAReason() {
    let head = "LUT_3D_SIZE 2\n"
    #expect(refusal(head + corners) == "")
    #expect(refusal("LUT_1D_SIZE 2\n0 0 0\n1 1 1\n" + head + corners).contains("combines a 1D and a 3D"))
    #expect(refusal(head + "LUT_1D_SIZE 2\n" + corners).contains("combines a 1D and a 3D"))
    #expect(refusal("LUT_1D_SIZE 2\n0 0 0\n1 1 1\n").contains("1D LUT"))
    #expect(refusal(head + corners + "0 0 0\n").contains("9 colours but should have 8"))
    #expect(refusal(head + corners.dropLast(6)).contains("7 colours but should have 8"))
    for word in ["nan", "NaN", "inf", "-inf", "infinity", "1e999", "1e60", "65505", "0,5", "x"] {
        #expect(refusal(head + corners.dropLast(6) + "1 1 \(word)\n").contains("Line 9"), "\(word)")
        #expect(refusal(head + corners.dropLast(6) + "\(word) 1 1\n").contains("Line 9"), "\(word)")
    }
    #expect(refusal(head + "0 0\n" + corners).contains("3 numbers"))
    #expect(refusal("LUT_3D_SIZE 1\n0 0 0\n").contains("between 2 and 65"))
    #expect(refusal("LUT_3D_SIZE 66\n").contains("between 2 and 65"))
    #expect(refusal("LUT_3D_SIZE 1e4\n").contains("between 2 and 65"))
    #expect(refusal(head + head + corners).contains("more than one"))
    #expect(refusal(head + "DOMAIN_MAX 1 0 1\n" + corners).contains("range is empty"))
    #expect(refusal(head + "LUT_IN_VIDEO_RANGE\n" + corners).contains("LUT_IN_VIDEO_RANGE"))
    #expect(refusal("").contains("isn't a 3D LUT") && refusal("hello").contains("unknown entry"))
    #expect(throws: CubeFileError.self) { try CubeFile(data: Data(count: 32_000_001)) }
}

@Test func cubeIdentityReturnsItsInput() throws {
    var random = SystemRandomNumberGenerator()
    for size in [2, 17, 33, 65] {
        let identity = try CubeFile(title: nil, size: size) { ($0, $1, $2) }
        for _ in 0..<500 {
            let c = (0..<3).map { _ in Double.random(in: 0...1, using: &random) }
            let out = identity.sample(c[0], c[1], c[2])
            #expect(abs(out.0 - c[0]) < 1e-6 && abs(out.1 - c[1]) < 1e-6 && abs(out.2 - c[2]) < 1e-6)
        }
        #expect(identity.sample(1, 1, 1) == (1, 1, 1) && identity.sample(0, 0, 0) == (0, 0, 0))
        #expect(identity.sample(-5, 9, .nan) == (0, 1, 0))
    }
}

@Test func cubeSampleFollowsTheTetrahedra() throws {
    // Each of the six orders of r, g and b takes its own path over two edges of the cell.
    let weights: [[Double]] = [[0, 0, 0], [3, 1, 4], [1, 5, 9], [2, 6, 5], [3, 5, 8], [9, 7, 9], [3, 2, 3], [8, 4, 6]]
    let lut = try CubeFile(title: nil, size: 2) { r, g, b in
        let v = weights[Int(r) + 2 * Int(g) + 4 * Int(b)]
        return (v[0], v[1], v[2])
    }
    for c in [[0.7, 0.4, 0.1], [0.7, 0.1, 0.4], [0.4, 0.1, 0.7], [0.4, 0.7, 0.1], [0.1, 0.7, 0.4], [0.1, 0.4, 0.7]] {
        let order = [0, 1, 2].sorted { c[$0] > c[$1] }
        var expected = [0.0, 0.0, 0.0], corner = 0
        for axis in order {
            let before = weights[corner]
            corner += 1 << axis
            for i in 0..<3 { expected[i] += c[axis] * (weights[corner][i] - before[i]) }
        }
        let out = lut.sample(c[0], c[1], c[2])
        #expect(abs(out.0 - expected[0]) < 1e-9 && abs(out.1 - expected[1]) < 1e-9 && abs(out.2 - expected[2]) < 1e-9)
    }
}

@Test func cubeUsesItsDomain() throws {
    let lut = try cube("LUT_3D_SIZE 2\nDOMAIN_MIN -1 0 0\nDOMAIN_MAX 3 1 1\n" + corners)
    #expect(lut.sample(1, 0, 0) == (0.5, 0, 0) && lut.sample(-1, 0, 0) == (0, 0, 0) && lut.sample(3, 0, 0) == (1, 0, 0))
}

@Test func cubeWritesWhatItReads() throws {
    let lut = try CubeFile(title: "Neutral \"709\"\nx", size: 17) { (pow($0, 2.2) * 1e-5, $1 / 3, 1.5 - $2) }
    let back = try cube(lut.text())
    #expect(back.table == lut.table && back.size == 17 && back.title == "Neutral  709  x")
    #expect(try cube(back.text()) == back)
    #expect(throws: CubeFileError.self) { try CubeFile(title: nil, size: 2) { r, _, _ in (.nan, r, 0) } }
}

// MARK: Look catalog

private func json(_ looks: [Look]) throws -> [[String: Any]] {
    try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(looks)) as? [[String: Any]])
}

private func film(_ id: String, change: (inout FilmSettings) -> Void = { _ in }) -> Look {
    var settings = FilmSettings(stockID: "vision250d", printID: "vision2383")
    change(&settings)
    return Look(id: id, name: id, kind: .film(settings))
}

private func catalog(_ entries: [Any]) throws -> LookCatalog {
    try LookCatalog(data: JSONSerialization.data(withJSONObject: entries))
}

@Test func catalogKeepsOrderAndDropsBadEntries() throws {
    let good = [film("film.b"), Look(id: "film.a", name: "A", kind: .cube(file: "bundle:a.cube", input: .appleLog2)),
                film("film.slide") { $0.printID = nil }]
    var entries: [Any] = try json(good)
    var unnamed = try json([film("film.x")])[0]
    unnamed["name"] = nil
    entries.insert(unnamed, at: 1)
    entries.insert(7, at: 2)
    entries += try json([film("film.b"), film("film.loud") { $0.grain = 3 }])
    let result = try catalog(entries)
    #expect(result.looks == good)
    #expect(result.dropped.map(\.position) == [2, 3, 6, 7])
    #expect(result.dropped.map(\.id) == ["film.x", nil, "film.b", "film.loud"])
    #expect(result.dropped[0].reason == "name is missing" && result.dropped[3].reason == "grain is outside 0 to 2")
    #expect(result.dropped[2].reason.contains("same id"))
}

@Test func catalogChecksValues() {
    func cubeLook(_ file: String, strength: Double = 1) -> Look {
        Look(id: "cube.1", name: "x", kind: .cube(file: file, input: .rec709), strength: strength)
    }
    #expect(LookCatalog.problem(with: cubeLook("abc.cube")) == nil)
    for bad in [cubeLook(""), cubeLook("bundle:"), cubeLook("../a.cube"), cubeLook("/a.cube"), cubeLook("a.cube", strength: 1.1),
                cubeLook("a.cube", strength: .nan), film(""), film("a") { $0.stockID = "" }, film("a") { $0.printID = "" },
                film("a") { $0.gateWidthMM = 0 }, film("a") { $0.pushPullStops = -3 }] {
        #expect(LookCatalog.problem(with: bad) != nil, "\(bad)")
    }
}

@Test func catalogRefusesAFileThatIsNoList() {
    #expect(throws: (any Error).self) { try LookCatalog(data: Data("{}".utf8)) }
}

/// WP-30 writes the file, WP-22 and WP-42 add to it. Every entry has to be usable.
private let shippedLooks = URL(filePath: #filePath).deletingLastPathComponent()
    .appending(path: "../../../../App/Resources/looks.json").standardizedFileURL

@Test(.enabled(if: FileManager.default.fileExists(atPath: shippedLooks.path), "looks.json isn't there yet"))
func shippedLooksAreValid() throws {
    let catalog = try LookCatalog(data: Data(contentsOf: shippedLooks))
    #expect(!catalog.looks.isEmpty && catalog.dropped.isEmpty)
}

/// scripts/bake-looks.sh writes one LUT for each film look. They stand in for the film engine.
@Test func bakedLooksAreValid() throws {
    let looks = try LookCatalog(data: Data(contentsOf: shippedLooks)).looks.filter {
        if case .film = $0.kind { true } else { false }
    }
    #expect(looks.count == 9)
    let folder = shippedLooks.deletingLastPathComponent().appending(path: "LUTs")
    for look in looks {
        let cube = try CubeFile(data: Data(contentsOf: folder.appending(path: "\(look.id).cube")))
        #expect(cube.size == 33 && cube.title == look.id)
        let grey = cube.sample(0.4883, 0.4883, 0.4883)
        // Old slide is cool on purpose: that is how the engine models its film.
        #expect(max(grey.0, grey.1, grey.2) - min(grey.0, grey.1, grey.2) < (look.id == "film.slide64" ? 0.05 : 0.03), "\(look.id): \(grey)")
        #expect((0.35...0.55).contains(grey.1), "\(look.id): \(grey)")
        let ramp = (0...100).map { cube.sample(Double($0) / 100, Double($0) / 100, Double($0) / 100).1 }
        #expect(zip(ramp, ramp.dropFirst()).allSatisfy { $0 <= $1 + 0.0002 }, "\(look.id)")
        #expect(cube.sample(0.6, 0.3, 0.3) != cube.sample(0.3, 0.3, 0.6), "\(look.id)")
    }
}

@Test func aToneTakesColourOutAndNothingElse() throws {
    var tone = FilmTone(saturation: 0.65, shadows: 0.35, softness: 3, grainColour: 0.3)
    let grey = tone.lessColour((0.18, 0.18, 0.18)), red = tone.lessColour((1, 0, 0))
    #expect(abs(grey.0 - 0.18) < 1e-9 && abs(grey.1 - 0.18) < 1e-9 && abs(grey.2 - 0.18) < 1e-9)
    // As bright as before, with 65% of the distance to grey.
    #expect(abs(0.2627002120 * red.0 + 0.6779980715 * red.1 + 0.0593017165 * red.2 - 0.2627002120) < 1e-9)
    #expect(abs(red.0 - red.1 - 0.65) < 1e-9 && abs(red.1 - red.2) < 1e-9)
    tone.saturation = 1
    #expect(tone.lessColour.rows == [1, 0, 0, 0, 1, 0, 0, 0, 1])

    tone.softness = 4.1
    let looks = try LookCatalog(data: Data(contentsOf: shippedLooks)).looks
    var soft = try #require(looks.first { $0.id == "film.soft100.print83" })
    guard case .film(var film) = soft.kind else { return }
    #expect(film.tone != nil && looks.filter { if case .film(let other) = $0.kind { other.tone != nil } else { false } }.count == 1)
    film.tone = tone
    soft.kind = .film(film)
    #expect(LookCatalog.problem(with: soft) != nil)
    // A photo from before has no tone in its file.
    let old = Data(#"{"stockID":"a","exposureEV":0,"printEV":0,"pushPullStops":0,"grain":1,"halation":1,"mist":0,"vignette":0,"gateWeave":0,"gateWidthMM":36}"#.utf8)
    #expect(try JSONDecoder().decode(FilmSettings.self, from: old).tone == nil)
}
