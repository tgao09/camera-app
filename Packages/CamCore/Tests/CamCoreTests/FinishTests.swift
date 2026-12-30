import CamCore
import Foundation
import Testing

private func job(_ look: String = "film.day250.print83") -> FinishJob {
    FinishJob(takeID: UUID(), look: Look(id: look, name: "Day 250", kind: .film(FilmSettings(stockID: "vision250d", printID: "vision2383"))),
              preset: .share, framing: .r239, seed: 7, addedAt: Date(timeIntervalSince1970: 1_798_000_000))
}

@Test func greysStayExactInRec709() {
    for step in 0...100 {
        let grey = Double(step) / 100
        let light = FinishColour.rec709(p3: (grey, grey, grey))
        for channel in [light.0, light.1, light.2] { #expect(abs(channel - grey) < 1e-5, "\(grey): \(light)") }
    }
    let codes = FinishColour.codes(p3: (0.18, 0.18, 0.18))
    #expect(abs(codes.1 - 0.4587) < 0.0005)
    let white = FinishColour.yCbCr10(codes: (1, 1, 1)), black = FinishColour.yCbCr10(codes: (0, 0, 0))
    #expect(abs(white.y - 940) < 1e-9 && abs(white.cb - 512) < 1e-9 && abs(white.cr - 512) < 1e-9 && black.y == 64)
}

@Test func vividColoursFitSoftlyAndKeepTheirBrightness() {
    func luminance(_ c: (Double, Double, Double)) -> Double { 0.2126 * c.0 + 0.7152 * c.1 + 0.0722 * c.2 }
    let steps = stride(from: 0.0, through: 1, by: 0.1).map { $0 }
    for red in steps { for green in steps { for blue in steps {
        let plain = CubeLook.p3To709((red, green, blue)), fitted = FinishColour.rec709(p3: (red, green, blue))
        #expect(min(fitted.0, fitted.1, fitted.2) >= 0 && max(fitted.0, fitted.1, fitted.2) <= 1)
        #expect(abs(luminance(fitted) - luminance(plain)) < 1e-6, "\(red) \(green) \(blue)")
    } } }
    // Skin and other ordinary colors aren't touched.
    let skin = (0.5, 0.35, 0.28), same = FinishColour.rec709(p3: skin), plain = CubeLook.p3To709(skin)
    #expect(same == plain)
    // Going from grey to the strongest green, the color never jumps and never turns back.
    var last = -1.0
    for step in 0...200 {
        let vivid = Double(step) / 200
        let c = FinishColour.rec709(p3: (0.5 - 0.5 * vivid, 0.5, 0.5 - 0.5 * vivid))
        // The share of the way from grey to the edge of Rec.709.
        let share = (luminance(c) - min(c.0, c.2)) / luminance(c)
        #expect(step == 0 || share > last && share - last < 0.02, "\(vivid)")
        last = share
    }
}

@Test func theQueueKeepsItsOrderAndSurvivesTheDisk() throws {
    var queue = FinishQueue()
    let first = job(), second = job("cube.abc")
    queue.add(first)
    queue.add(second)
    #expect(queue.next == first)
    #expect(try FinishQueue(jsonData: queue.jsonData()) == queue)
    queue.failed(first.id, problem: "No space")
    #expect(queue.next == second)
    queue.tryAgain(first.id)
    #expect(queue.next == first)
    queue.finished(first.id, pixelsPerSecond: 5e7)
    queue.finished(second.id, pixelsPerSecond: nil)
    #expect(queue.jobs.isEmpty && queue.pixelsPerSecond == 5e7)
}

@Test func aJobThatEndsTheAppStopsAfterTwoTries() throws {
    var queue = FinishQueue()
    let bad = job()
    queue.add(bad)
    queue.started(bad.id)
    queue = try FinishQueue(jsonData: queue.jsonData())
    #expect(queue.next?.id == bad.id)
    queue.started(bad.id)
    queue = try FinishQueue(jsonData: queue.jsonData())
    #expect(queue.next == nil && queue.jobs.first?.problem != nil)
    // Leaving the app isn't a crash.
    queue.tryAgain(bad.id)
    for _ in 0..<5 {
        queue.started(bad.id)
        queue.interrupted(bad.id)
        queue = try FinishQueue(jsonData: queue.jsonData())
    }
    #expect(queue.next?.id == bad.id)
}

@Test func progressTellsHowLongItTakes() {
    var progress = FinishProgress(totalFrames: 1000, pixelsPerFrame: 1000)
    #expect(progress.text == "0%")
    progress.usualPixelsPerSecond = 10_000
    #expect(progress.secondsLeft == 100 && progress.text == "0%, about 2 min left")
    progress.frames = 500
    progress.workedSeconds = 5
    #expect(progress.ownPixelsPerSecond == 100_000 && progress.secondsLeft == 5)
    #expect(progress.text == "50%, less than a minute left")
    #expect(FinishProgress(totalFrames: 0, pixelsPerFrame: 0).fraction == 0)
}

@Test func presetsKnowTheirSize() {
    #expect(FinishPreset.hevcBitsPerSecond(width: 3840, height: 2160, fps: 24) == 60_000_000)
    #expect(FinishPreset.hevcBitsPerSecond(width: 1920, height: 1080, fps: 24) == 15_000_000)
    #expect(FinishPreset.hevcBitsPerSecond(width: 640, height: 360, fps: 24) == 8_000_000)
    #expect(FinishPreset.hevcBitsPerSecond(width: 3840, height: 2160, fps: 60) == 120_000_000)
    #expect(FinishPreset.share.estimatedBytes(width: 3840, height: 2160, fps: 24, seconds: 60) == 450_000_000)
    #expect(FinishPreset.master.codec == .proRes422LT && FinishPreset.log.codec == .proRes422LT)
    let minute = StorageEstimate.bytesPerSecond(FormatChoice.standardMode(.log2)) * 60
    #expect(abs(Double(FinishPreset.master.estimatedBytes(width: 3840, height: 2160, fps: 24, seconds: 60)) - minute) < 1000)
}

@Test func aWaitingCopyIsNotToBlame() {
    var queue = FinishQueue()
    let job = FinishJob(takeID: UUID(), look: Look(id: "cube.a", name: "A", kind: .cube(file: "a.cube", input: .appleLog2)),
                        preset: .share, seed: 1)
    queue.add(job)
    queue.started(job.id)       // the app ended here once
    queue.started(job.id)
    queue.held(job.id)
    #expect(queue.next?.starts == 1)
    queue.held(job.id)
    queue.held(job.id)
    #expect(queue.next?.starts == 0)
}

@Test func finishedExportsStayInTheListUntilTheyAreTakenOff() throws {
    var queue = FinishQueue()
    let old = try JSONDecoder().decode(FinishQueue.self, from: Data(#"{"version":1,"jobs":[]}"#.utf8))
    #expect(old.done.isEmpty)
    let exports = (0..<12).map { FinishedExport(id: UUID(), folder: "2026-12-27", fileName: "\($0).mov", title: "\($0)") }
    for export in exports { queue.finished(export.id, pixelsPerSecond: nil, export: export) }
    #expect(queue.done.count == FinishQueue.mostDone && queue.done.first == exports[11])
    let again = FinishedExport(id: UUID(), folder: "2026-12-27", fileName: "11.mov", title: "again")
    var other = queue
    other.finished(again.id, pixelsPerSecond: 5, export: again)
    #expect(other.done.count == FinishQueue.mostDone && other.done.first == again && other.done[1] == exports[10] && other.pixelsPerSecond == 5)
    queue.savedToPhotos(exports[11].id)
    queue.removeDone(exports[10].id)
    queue = try FinishQueue(jsonData: queue.jsonData())
    #expect(queue.done.first?.isInPhotos == true && queue.done.count == 9 && queue.done[1] == exports[9])
    #expect(exports[0].place == "On My iPhone > ProCam > Takes > 2026-12-27")
}
