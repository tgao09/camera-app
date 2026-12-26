import CamCore
import Foundation

/// One step of the test bench. The IDs are fixed, see docs/spec/10-tests-and-report.md.
@MainActor protocol BenchCheck {
    var id: Int { get }
    var name: String { get }                // for the report
    var title: String { get }               // for the screen
    /// What the person does and what happens, in plain words.
    var instruction: String { get }
    var estimatedSeconds: Double { get }
    /// This check asks the person to leave the app. In every other one, that spoils the result.
    var expectsLeaving: Bool { get }
    /// Notes values and problems in `bench` while it goes. Throwing ends the check and keeps what was noted.
    func measure(_ bench: BenchContext) async throws
}

/// Ends a check that can't run here. It counts as skipped, with this reason.
struct BenchSkip: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}

struct BenchProblem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

extension BenchCheck {
    var expectsLeaving: Bool { false }

    /// Always ends with a result, whatever goes wrong.
    func run(_ bench: BenchContext) async -> BenchCheckResult {
        let began = ContinuousClock.now
        var status: BenchCheckResult.Status?
        bench.note("heatAtStart", bench.snapshot.thermal.rawValue)
        do {
            try await measure(bench)
        } catch let skip as BenchSkip {
            status = .skipped
            bench.problem(skip.localizedDescription)
        } catch is CancellationError {
            status = .skipped
            bench.problem("Skipped by hand.")
        } catch {
            Log.error(.bench, "check failed", ["check": id, "error": "\(error)"])
            status = .failed
            // The description is for people. The report needs the cause.
            bench.problem(error.localizedDescription)
            let cause = "\(error)"
            if cause != error.localizedDescription { bench.note("cause", cause) }
        }
        bench.note("heatAtEnd", bench.snapshot.thermal.rawValue)
        let result = BenchCheckResult(id: id, name: name,
                                      status: status ?? (bench.problems.isEmpty ? (bench.isUnsure ? .unsure : .passed) : .failed),
                                      seconds: (ContinuousClock.now - began) / .seconds(1), values: bench.values,
                                      errors: bench.problems, answer: bench.answers.isEmpty ? nil : bench.answers.joined(separator: " "))
        Log.info(.bench, "check ended", ["check": id, "status": result.status.rawValue, "seconds": result.seconds])
        return result
    }
}

@MainActor enum BenchChecks {
    static let all: [any BenchCheck] = [
        FormatsCheck(), ControlsCheck(), LayoutsCheck(), LensesCheck(), StorageCheck(),
        LogTakeCheck(id: 6, name: "ProRes Log 2", title: "Record 20 seconds", layout: .singleStream, codec: .proRes422HQ),
        LogTakeCheck(id: 7, name: "ProRes, fallback", title: "Record the other way", layout: .movieFile, codec: .proRes422HQ),
        LogTakeCheck(id: 8, name: "HEVC Log 2", title: "Record a small file", layout: .singleStream, codec: .hevc10),
        OpenGateCheck(), PreviewCheck(), ClipPointCheck(), OwnLogCheck(), PhotosCheck(), FilmEngineCheck(), InterruptionCheck(),
    ]

    static var estimatedMinutes: Int { Int((all.reduce(0) { $0 + $1.estimatedSeconds } / 60 * 1.25).rounded(.up)) }
}
