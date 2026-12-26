import Foundation
import Testing
@testable import ProCam

private func entry(_ message: String, _ level: Log.Level = .info, daysAgo: Double = 0,
                   values: [String: any Sendable] = [:]) -> LogEntry {
    LogEntry(date: .now.addingTimeInterval(-daysAgo * 86_400), level: level, category: .app, message: message, values: values)
}

private func logNames(_ folder: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("log-") }.sorted()
}

@Test func logLinesAreJSONAndKeepTheirNumbers() async throws {
    let folder = try AppFolders.temporary().reports()
    let file = LogFile(folder: { folder })
    file.append(entry("line\nbreak", values: ["iso": 400, "cost": 0.61, "ok": true, "path": "a/b", "odd": Double.nan]))
    await file.flush()
    let text = try String(contentsOf: folder.appending(path: "log-\(AppFolders.day(.now)).txt"), encoding: .utf8)
    #expect(text.hasSuffix("\n") && text.dropLast().contains("\n") == false)
    #expect(text.contains(#""values":{"cost":0.61,"iso":400,"odd":"nan","ok":true,"path":"a/b"}"#))
    let read = try LogEntry.decoder().decode(LogEntry.self, from: Data(text.utf8))
    #expect(read.message == "line\nbreak")
    #expect(read.values["iso"] == .int(400))
}

@Test func errorsAreWrittenAtOnceAndTheRestSoon() async throws {
    let folder = try AppFolders.temporary().reports()
    let file = LogFile(folder: { folder }, flushDelay: 3600)
    file.append(entry("waits"))
    file.append(entry("now", .error))
    try await within { while try logNames(folder).isEmpty { try await Task.sleep(for: .milliseconds(10)) } }

    let other = try AppFolders.temporary().reports()
    let soon = LogFile(folder: { other }, flushDelay: 0.05)
    soon.append(entry("soon"))
    try await within { while try logNames(other).isEmpty { try await Task.sleep(for: .milliseconds(10)) } }
}

@Test func problemsComeFromEarlierDaysTooAndOldFilesGo() async throws {
    let folder = try AppFolders.temporary().reports()
    let file = LogFile(folder: { folder })
    file.append(entry("too old", .error, daysAgo: 20))
    file.append(entry("yesterday", .error, daysAgo: 1))
    file.append(entry("fine", daysAgo: 1))
    file.append(entry("careful", .warning))
    let problems = await file.recentProblems()
    #expect(problems.count == 2)
    #expect(problems.first?.contains("yesterday") == true)
    #expect(problems.last?.contains("careful") == true)
    let newest = await file.recentProblems(1)
    #expect(newest == [problems[1]])
    #expect(try logNames(folder).count == 2)
}

@Test func theLogNeverOutgrowsItsLimit() async throws {
    let folder = try AppFolders.temporary().reports()
    let file = LogFile(folder: { folder }, maxBytes: 20_000)
    file.append(entry("yesterday", .error, daysAgo: 1))
    for number in 0..<1000 { file.append(entry("entry \(number)", .error)) }
    await file.flush()
    let names = try logNames(folder)
    #expect(names == ["log-\(AppFolders.day(.now)).txt"])
    let data = try Data(contentsOf: folder.appending(path: names[0]))
    #expect(data.count <= 20_000)
    let lines = data.split(separator: UInt8(ascii: "\n"))
    let first = try LogEntry.decoder().decode(LogEntry.self, from: Data(lines[0]))
    let last = try LogEntry.decoder().decode(LogEntry.self, from: Data(lines[lines.count - 1]))
    #expect(first.message.hasPrefix("entry "))
    #expect(last.message == "entry 999")
}
