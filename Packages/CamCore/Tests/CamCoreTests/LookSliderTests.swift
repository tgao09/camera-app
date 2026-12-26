import Foundation
import Testing
@testable import CamCore

private let film = Look(id: "film.a", name: "A", kind: .film(FilmSettings(stockID: "a", printID: "b")))
private let lut = Look(id: "cube.a", name: "A", kind: .cube(file: "a.cube", input: .rec709))

@Test func everySliderMovesItsOwnValue() throws {
    #expect(film.sliders.count == 7 && lut.sliders.count == 6)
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
