import Foundation
import Testing
@testable import CamCore

@Test func contractsRoundTripThroughJSON() throws {
    let mode = VideoMode(source: .log2, width: 3840, height: 2160, rate: .fps24, codec: .proRes422HQ)
    let plan = TakePlan(mode: mode, stop: .mm48, fileName: "A001_1530_48mm_LOG2.mov",
                        usesProStorage: true, recordsAudio: true,
                        look: Look(id: "film.a", name: "A", kind: .film(FilmSettings(stockID: "vision250d", printID: nil))),
                        framing: .r239)
    let result = TakeResult(plan: plan, startedAt: Date(timeIntervalSince1970: 0), durationSeconds: 1,
                            videoFrames: 24, droppedFrames: 0, failedAppends: 0, bytes: 1,
                            firstFrame: nil, endReason: "user")
    let back = try JSONDecoder().decode(TakeResult.self, from: JSONEncoder().encode(result))
    #expect(back == result)
    var look = Look(id: "film.a", name: "A", kind: .film(FilmSettings(stockID: "vision250d", printID: "vision2383")))
    #expect(try JSONDecoder().decode(Look.self, from: JSONEncoder().encode(look)) == look)
    look.kind = .cube(file: "a.cube", input: .appleLog2)
    #expect(try JSONDecoder().decode(Look.self, from: JSONEncoder().encode(look)) == look)
    let request = ExposureRequest(aperture: .manual(2.8), shutterSeconds: .manual(1 / 48), iso: .auto)
    #expect(try JSONDecoder().decode(ExposureRequest.self, from: JSONEncoder().encode(request)) == request)
    #expect(!request.isFullyManual)
}
