import Foundation
import Testing
@testable import CamCore

private let film = Look(id: "film.a", name: "A", kind: .film(FilmSettings(stockID: "a", printID: "b")))
private let lut = Look(id: "cube.a", name: "A", kind: .cube(file: "a.cube", input: .rec709))

@Test func everySliderMovesItsOwnValue() throws {
    #expect(film.sliders.count == 11 && lut.sliders.count == 9)
    for look in [film, lut] {
        for slider in LookSlider.allCases {
            #expect((look[slider] != nil) == look.sliders.contains(slider))
            var changed = look
            changed[slider] = slider.range.upperBound == 1 && slider == .strength ? 0.5 : slider.range.upperBound
            for other in look.sliders { #expect((changed[other] != look[other]) == (other == slider), "\(slider), \(other)") }
            #expect((changed == look) == !look.sliders.contains(slider))
            #expect(LookCatalog.problem(with: changed) == nil)
        }
    }
    // Files from before the anamorphic slider stay readable, and at 0 it isn't written.
    let plain = try JSONEncoder().encode(LookEffects(halation: 1))
    #expect(!String(decoding: plain, as: UTF8.self).contains("anamorphic"))
    #expect(try JSONDecoder().decode(LookEffects.self, from: plain).anamorphic == 0)
    #expect(film.forPhotos == film && Look.log(LookEffects(anamorphic: 1)).forPhotos[.anamorphic] == 0)
    let corner = LiveLookMath.bent(x: 1, y: 1, amount: 1), side = LiveLookMath.bent(x: 1, y: 0, amount: 1)
    #expect(corner == (1, 1) && side.x < 1 && side.x > 0.97)
    // Back to the start is the plain LUT again.
    var changed = lut
    changed[.grain] = 1
    #expect(changed.effects == LookEffects(grain: 1))
    changed[.grain] = 0
    #expect(changed == lut)
}

@Test func theRangesAreThoseOfTheCatalog() {
    for look in [film, lut] {
        for slider in look.sliders {
            for (value, isGood) in [(slider.range.lowerBound, true), (slider.range.upperBound, true),
                                    (slider.range.lowerBound - 0.1, false), (slider.range.upperBound + 0.1, false)] {
                var changed = look
                changed[slider] = value
                #expect((LookCatalog.problem(with: changed) == nil) == isGood, "\(slider) \(value)")
            }
        }
    }
}

@Test func valuesFromTheSettingsAreChecked() {
    let moved = film.moved(to: ["exposure": 9, "grain": 0.504, "strength": 0.2, "sharpness": 3, "mist": .nan])
    #expect(moved[.exposure] == 2 && moved[.grain] == 0.5 && moved[.mist] == 0 && moved.strength == 1)
    #expect(LookSlider.exposure.rounded(-0.04).sign == .plus)
    #expect(LookSlider.exposure.text(0.5) == "+0.5" && LookSlider.pushPull.text(-1) == "-1.0")
    #expect(LookSlider.exposure.text(0) == "0" && LookSlider.grain.text(1.5) == "150")
}

@Test func savedLooksGetPlainIDs() {
    #expect(SavedLookName.id(for: "Warm, Évening!", taken: []) == "mine.warm-vening")
    #expect(SavedLookName.id(for: "Warm", taken: ["mine.warm", "mine.warm-2"]) == "mine.warm-3")
    #expect(SavedLookName.id(for: "夜", taken: []) == "mine.look")
    #expect(SavedLookName.id(for: String(repeating: "a", count: 200), taken: []).count == 45)
    #expect(SavedLookName.suggestion(for: "Day 250", taken: ["Day 250 copy"]) == "Day 250 copy 2")
    let name = TakeName(series: .photo, number: 1, hour: 15, minute: 30, stop: .mm24)
    #expect(name.finished(lookID: "mine.warm", existing: []) == "P0001_1530_24mm_LOOK-warm.heic")
}

@Test func aCoatingGoesOnceAroundTheColorWheel() {
    #expect(LookEffects(flareTint: 0.5).flareHue == LookSlider.usualFlareHue)
    let blue = LiveLookMath.coating(hue: LookSlider.usualFlareHue), red = LiveLookMath.coating(hue: 0)
    #expect(blue.blue == 1 && blue.red < 0.13 && blue.green > 0.3 && blue.green < 0.5)
    #expect(red.red == 1 && red.green < 0.13 && red.blue < 0.13)
    let around = LiveLookMath.coating(hue: 1)
    #expect(abs(around.red - red.red) < 1e-9 && abs(around.blue - red.blue) < 1e-9)
    #expect(LookSlider.flareHue.text(LookSlider.usualFlareHue) == "Blue" && LookSlider.flareHue.text(1) == "Red")
    // Plain effects stay as short in the file as before.
    let plain = try? JSONEncoder().encode(LookEffects(halation: 1))
    #expect(plain.map { !String(decoding: $0, as: UTF8.self).contains("flare") } == true)
}

@Test func flareSlidersShowOnlyWhenTheyDoSomething() {
    var look = lut
    #expect(!look.usefulSliders.contains(.flareTint) && look.usefulSliders.count == 7)
    look[.anamorphic] = 0.5
    #expect(look.usefulSliders.contains(.flareTint) && !look.usefulSliders.contains(.flareHue))
    look[.flareTint] = 0.5
    #expect(look.usefulSliders == look.sliders)
}

@Test func theLensIsSoftAtItsSidesButNotEvenly() {
    let soft = LiveLookMath.edgeSoftness, steps = (-50...50).map { Double($0) / 50 }
    // The middle of the picture stays sharp, and nothing gets softer than the limit.
    for y in steps where abs(y) <= 0.4 { for x in steps where abs(x) <= 0.25 { #expect(soft(x, y) < 0.02, "\(x), \(y)") } }
    for y in steps { for x in steps { #expect((0...1.2).contains(soft(x, y))) } }
    // No two corners and no two sides alike, but all of them soft.
    let places = [(-1.0, -1.0), (1, -1), (-1, 1), (1, 1), (-1, 0), (1, 0)].map { soft($0.0, $0.1) }
    #expect(places.allSatisfy { $0 > 0.3 })
    for (index, one) in places.enumerated() where index < 4 {
        for two in places[..<4].dropFirst(index + 1) { #expect(abs(one - two) > 0.1, "\(places)") }
    }
    #expect(places[4] > places[5] + 0.3)
    // It changes slowly from place to place, so no line shows where the softness starts.
    for y in steps { for (one, two) in zip(steps, steps.dropFirst()) {
        #expect(abs(soft(one, y) - soft(two, y)) < 0.08 && abs(soft(y, one) - soft(y, two)) < 0.08, "\(one), \(y)")
    } }
}

@Test func aFlareStartsSoftlyAndAlwaysGrows() {
    let levels = (0...400).map { 0.3 * pow(2, Double($0) / 80) }       // five stops
    let strengths = levels.map(LiveLookMath.flareStrength)
    for (one, two) in zip(strengths, strengths.dropFirst()) { #expect(two >= one && two - one < 0.5) }
    #expect(LiveLookMath.flareStrength(0.5) == 0 && LiveLookMath.flareStrength(0.9) < 0.5)
    #expect(abs(LiveLookMath.flareStrength(2) - 12) < 1e-9 && LiveLookMath.flareStrength(8) < 30)
}
