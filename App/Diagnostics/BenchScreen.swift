import CamCore
import SwiftUI

/// Takes the place of the camera's controls during the test. The live picture stays behind it.
struct BenchScreen: View {
    let model: AppModel
    let layout: MainLayout

    private var bench: BenchRunner { model.bench }

    var body: some View {
        switch bench.stage {
        case .closed:
            EmptyView()
        case .intro:
            card { intro }
                // Things get fixed in the Settings app or with a charger, and nothing says when.
                .task {
                    while !Task.isCancelled {
                        bench.lookAtPhone(model)
                        try? await Task.sleep(for: .seconds(2))
                    }
                }
        case .ready(let id):
            if let check = BenchRunner.check(id) { card { ready(check) } }
        case .running(let id):
            if let check = BenchRunner.check(id) { card(isLight: true) { running(check) } }
        case .finished:
            card { finished }
        }
    }

    /// At the bottom, so that the person can aim with the rest of the picture.
    private func card(isLight: Bool = false, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .foregroundStyle(.white)
            .padding(16)
            .frame(width: min(600, layout.safe.width))
            .background(.black.opacity(isLight ? 0.65 : 0.8), in: .rect(cornerRadius: 18))
            .frame(maxHeight: layout.safe.height, alignment: .bottom)
            .placed(layout.safe, alignment: .bottom)
    }

    // MARK: Before the first check

    @ViewBuilder private var intro: some View {
        @Bindable var bindable = bench
        title("Test this phone")
        BenchText {
            text("\(BenchChecks.all.count) short checks find out what this camera can do. They take about \(BenchChecks.estimatedMinutes) minutes. You need a bright lamp and a plain wall. At the end you send one report. It has no pictures, names or places.")
            ForEach(bench.warnings) { warning in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow).accessibilityHidden(true)
                    text(warning.text)
                    if warning.isStorage {
                        Button("Set it up") { bench.openStorageSettings() }.buttonStyle(BenchButtonStyle())
                    }
                }
            }
        }
        Toggle("Keep two of the test clips", isOn: $bindable.keepsClips)
            .font(.system(size: 15))
        HStack(spacing: 10) {
            Button(beginTitle) { bench.begin() }.buttonStyle(BenchButtonStyle(isMain: true))
            if !bench.hasBegun, !bench.openIDs.isEmpty { Button(againTitle) { bench.beginAgain() }.buttonStyle(BenchButtonStyle()) }
            if bench.hasBegun { Button("Start over") { bench.startOver() }.buttonStyle(BenchButtonStyle()) }
            Spacer(minLength: 0)
            closeButton
        }
    }

    /// After an update of the app, this is all that's left to do.
    private var againTitle: String {
        bench.openIDs.count == 1 ? "Only check \(bench.openIDs[0]) again" : "Only the \(bench.openIDs.count) that didn’t pass"
    }

    private var beginTitle: String {
        if bench.hasBegun, let next = bench.nextID { return "Go on with check \(next)" }
        return bench.warnings.isEmpty ? "Begin" : "Begin anyway"
    }

    // MARK: One check

    @ViewBuilder private func ready(_ check: any BenchCheck) -> some View {
        if let last = bench.last { BenchLastResult(result: last) { bench.repeatLast(on: model) } }
        caption(check)
        title(check.title)
        BenchText {
            text(check.instruction)
            notice
        }
        HStack(spacing: 10) {
            Button { bench.start(on: model) } label: { Text("Start").frame(minWidth: 120) }
                .buttonStyle(BenchButtonStyle(isMain: true))
            Button("Skip") { bench.skip() }.buttonStyle(BenchButtonStyle())
            Spacer(minLength: 0)
            closeButton
        }
    }

    @ViewBuilder private func running(_ check: any BenchCheck) -> some View {
        caption(check)
        if let question = bench.question {
            title(question.text)
            HStack(spacing: 10) {
                ForEach(question.options, id: \.self) { option in
                    Button(option) { bench.reply(option) }.buttonStyle(BenchButtonStyle(isMain: option == question.options.first))
                }
                Spacer(minLength: 0)
                skipButton
            }
        } else {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(bench.isEnding ? "Ending this check." : bench.line)
                        .font(.system(size: 17, weight: .semibold)).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                    ProgressView(timerInterval: bench.runBegan...bench.runBegan.addingTimeInterval(check.estimatedSeconds),
                                 countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                        .tint(.yellow)
                    if bench.isStuck {
                        text("This check doesn’t end. Swipe the app away and open it again. The test then goes on with the next check.")
                    }
                    notice
                }
                skipButton
            }
        }
    }

    private var skipButton: some View {
        Button("Skip") { bench.skip() }.buttonStyle(BenchButtonStyle())
            .disabled(bench.isEnding)
            .opacity(bench.isEnding ? 0.35 : 1)
    }

    /// The card that explains a stopped camera has no room here.
    @ViewBuilder private var notice: some View {
        if let notice = CameraNotice(model.camera.snapshot), notice != .starting {
            Text("\(notice.title). \(notice.text)").font(.system(size: 14)).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: After the last one

    @ViewBuilder private var finished: some View {
        title("Done. Now send the report.")
        BenchText {
            text(counts)
            ForEach(bench.file.checks.filter { $0.status != .passed }) { result in
                text("\(result.id == 0 ? "" : "\(result.id). ")\(result.name): \(result.errors.first ?? BenchLastResult.word(result.status))")
            }
        }
        HStack(spacing: 10) {
            SendReportButton(report: model.report).buttonStyle(BenchButtonStyle(isMain: true))
            Spacer(minLength: 0)
            if bench.openIDs.count > 1 { Button(againTitle) { bench.beginAgain() }.buttonStyle(BenchButtonStyle()) }
            if let last = bench.last, last.status != .passed {
                Button("Repeat check \(last.id)") { bench.repeatLast(on: model) }.buttonStyle(BenchButtonStyle())
            }
            closeButton
        }
    }

    private var counts: String {
        var parts = ["\(bench.count(.passed)) passed", "\(bench.count(.failed)) failed", "\(bench.count(.skipped)) skipped"]
        if bench.count(.unsure) > 0 { parts.append("\(bench.count(.unsure)) unclear") }
        return parts.joined(separator: ", ") + ". A failed check is a useful answer, and the camera works without it."
    }

    // MARK: Pieces

    private var closeButton: some View { Button("Close") { bench.close(on: model) }.buttonStyle(BenchButtonStyle()) }

    private func caption(_ check: any BenchCheck) -> some View {
        Text("Check \(check.id) of \(BenchChecks.all.count)").font(.system(size: 13)).monospacedDigit().foregroundStyle(.white.opacity(0.7))
    }

    private func title(_ title: String) -> some View {
        Text(title).font(.system(size: 17, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
    }

    private func text(_ text: String) -> some View {
        Text(text).font(.system(size: 15)).foregroundStyle(.white.opacity(0.9)).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Scrolls only when it doesn't fit, so that the buttons under it never leave the screen.
private struct BenchText<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            stack
            ScrollView { stack }
        }
    }

    private var stack: some View { VStack(alignment: .leading, spacing: 8) { content } }
}

/// How the check before went, and a second chance for it.
private struct BenchLastResult: View {
    let result: BenchCheckResult
    let again: () -> Void

    static func word(_ status: BenchCheckResult.Status) -> String {
        switch status {
        case .passed: "passed"
        case .failed: "failed"
        case .skipped: "skipped"
        case .unsure: "unclear"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: result.status == .passed ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(result.status == .passed ? .green : .orange)
                .accessibilityHidden(true)
            Text("Check \(result.id) \(Self.word(result.status))\(result.status == .passed ? "." : ". \(result.errors.first ?? "")")")
                .font(.system(size: 14)).lineLimit(2)
            Spacer(minLength: 0)
            if result.status != .passed { Button("Try again", action: again).buttonStyle(BenchButtonStyle()) }
        }
    }
}

private struct BenchButtonStyle: ButtonStyle {
    var isMain = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .lineLimit(1)
            .foregroundStyle(isMain ? .black : .white)
            .padding(.horizontal, 14)
            .frame(height: MainLayout.touch)
            .background(isMain ? Color.yellow : Color.white.opacity(0.18), in: .capsule)
            .contentShape(.capsule)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// On the main screen in place of the dial, until the test has run once on this version of iOS.
struct BenchOffer: View {
    let model: AppModel

    var body: some View {
        VStack(spacing: 10) {
            Text(model.bench.hasBegun ? "The phone test isn’t finished" : "Test this phone first")
                .font(.system(size: 17, weight: .semibold))
            Text("A guided test of about \(BenchChecks.estimatedMinutes) minutes finds out what this camera can do.")
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button(model.bench.hasBegun ? "Go on" : "Open the test") { model.bench.open(on: model) }
                    .buttonStyle(BenchButtonStyle(isMain: true))
                Button("Not now") { model.bench.putOff() }.buttonStyle(BenchButtonStyle())
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        .background(.black.opacity(0.75), in: .rect(cornerRadius: 18))
    }
}

/// Settings: the test stays in the app for good.
struct BenchRow: View {
    let model: AppModel

    var body: some View {
        Button { model.bench.open(on: model) } label: {
            LabeledContent("Phone test", value: state)
        }
        .disabled(model.screen.isTakeRunning)
    }

    private var state: String {
        if model.bench.hasBegun, let next = model.bench.nextID { return "At check \(next)" }
        return model.settings.benchIOSBuild == DeviceInfo.iosBuild ? "Done" : "Not done yet"
    }
}
