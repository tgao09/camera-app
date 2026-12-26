import CamCore
import SwiftUI

/// Takes the place of the camera's controls while a lens is being calibrated. The live picture stays behind it.
struct CalibrationScreen: View {
    let model: AppModel
    let layout: MainLayout

    var body: some View {
        // Without its layer nobody else clears the focus box, which belongs to one lens.
        content.onChange(of: model.camera.snapshot.stop.lens) { model.screen.focus.clear() }
    }

    @ViewBuilder private var content: some View {
        switch model.calibration.stage {
        case .closed:
            EmptyView()
        case .ready:
            card { ready }
        case .running(let status):
            CalibrationTarget(isFound: status.isFound).placed(target)
            RunningCard(status: status) { model.calibration.cancel() }.placed(layout.dial, alignment: .bottom)
        case .finished(let record):
            card { finished(record) }
        case .failed(let text):
            card { failed(text) }
        }
    }

    /// The central quarter of the picture, which is what gets measured.
    private var target: CGRect { layout.picture.insetBy(dx: layout.picture.width / 4, dy: layout.picture.height / 4) }

    private func card(@ViewBuilder _ content: () -> some View) -> some View {
        let width = min(600, layout.safe.width)
        return VStack(alignment: .leading, spacing: 10, content: content)
            .foregroundStyle(.white)
            .padding(16)
            .frame(width: width)
            .background(.black.opacity(0.8), in: .rect(cornerRadius: 18))
            .placed(layout.safe)
    }

    // MARK: Before a run

    @ViewBuilder private var ready: some View {
        let lens = model.calibration.lens
        let saved = model.calibration.records[lens]
        title("Calibrate zebras")
        Picker("Lens", selection: Binding(get: { lens }, set: { model.calibration.show($0) })) {
            ForEach(Lens.allCases, id: \.self) { Text("\($0.baseStop.rawValue) mm").tag($0) }
        }
        .pickerStyle(.segmented)
        if let saved {
            CalibrationResult(record: saved, isOutdated: model.calibration.isOutdated(saved))
        } else {
            text("Finds out where this lens really clips, so that the stripes are right. Until then they use a careful default.")
            text("Hold the phone close to a bright lamp, so that it fills the middle of the picture. It takes about a minute, and the camera goes back to your settings afterwards.")
        }
        HStack(spacing: 10) {
            button("Start", isMain: true) { model.calibration.start(on: model) }
            if saved != nil { button("Reset to default") { model.calibration.reset(lens) } }
            Spacer(minLength: 0)
            button("Close") { model.calibration.close() }
        }
    }

    // MARK: After a run

    @ViewBuilder private func finished(_ record: CalibrationRecord) -> some View {
        title("\(record.calibration.lens.baseStop.rawValue) mm measured")
        CalibrationResult(record: record, isOutdated: false)
        HStack(spacing: 10) {
            button("Use it", isMain: true) { model.calibration.use(record) }
            button("Again") { model.calibration.start(on: model) }
            Spacer(minLength: 0)
            button("Reset to default") {
                model.calibration.reset(record.calibration.lens)
                model.calibration.show(record.calibration.lens)
            }
            button("Close") { model.calibration.close() }
        }
    }

    @ViewBuilder private func failed(_ reason: String) -> some View {
        title("Not measured")
        text(reason)
        HStack(spacing: 10) {
            button("Again", isMain: true) { model.calibration.start(on: model) }
            Spacer(minLength: 0)
            button("Close") { model.calibration.close() }
        }
    }

    // MARK: Pieces

    private func title(_ title: String) -> some View { Text(title).font(.system(size: 17, weight: .semibold)) }

    private func text(_ text: String) -> some View {
        Text(text).font(.system(size: 14)).foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
    }

    private func button(_ title: String, isMain: Bool = false, action: @escaping () -> Void) -> some View {
        CalibrationButton(title: title, isMain: isMain, action: action)
    }
}

private struct CalibrationButton: View {
    let title: String
    var isMain = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(isMain ? .black : .white)
                .padding(.horizontal, 14)
                .frame(height: MainLayout.touch)
                .background(isMain ? Color.yellow : Color.white.opacity(0.18), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }
}

/// Where the lamp has to be. Green once its light is proven to clip.
private struct CalibrationTarget: View {
    let isFound: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 10)
            .strokeBorder(isFound ? Color.green : .white, lineWidth: isFound ? 4 : 2)
            .shadow(color: .black, radius: 2)       // or a white line would vanish on the lamp
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct RunningCard: View {
    let status: Calibrator.Status
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(instruction)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(status.isFound && status.step != .lostLamp ? .green : .white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                if status.isFound {
                    ProgressView(value: status.progress).tint(.green)
                } else {
                    // Full when there is enough of the lamp for the run to start. The share says nothing about
                    // how bright it is, so a lamp that is too dim leaves the bar empty.
                    ProgressView(value: isTooDim ? 0 : min(status.share / Calibrator.wantedShare, 1)).tint(.white)
                }
                Text(caption)
                    .font(.system(size: 13)).monospacedDigit().foregroundStyle(.white.opacity(0.8))
            }
            CalibrationButton(title: "Cancel", action: cancel)
                .disabled(status.step == .restoring)
                .opacity(status.step == .restoring ? 0.35 : 1)
        }
        .foregroundStyle(.white)
        .padding(12)
        .background(.black.opacity(0.75), in: .rect(cornerRadius: 16))
    }

    private var isTooDim: Bool { status.step == .tooDark && !status.isFound }

    private var caption: String {
        if isTooDim { return "It fills enough of the target, but its light is too dim." }
        return "\(Int((status.share * 100).rounded()))% of the target is \(status.isFound ? "clipped" : "evenly bright")"
    }

    private var instruction: String {
        switch status.step {
        case .starting: "Getting the camera ready."
        case .aiming where status.isFound: "Found it. Hold still."
        case .aiming: "Point the camera at a bright lamp. Get closer."
        case .tooDark where status.isFound: "Found it. Hold still."
        case .tooDark: "This isn’t bright enough. Get closer or use a brighter lamp."
        case .measuring: "Found it. Hold still."
        case .lostLamp: "Bring the lamp back into the frame."
        case .checkingRAW: "Checking the sensor. Hold still."
        case .restoring: "Putting your settings back."
        }
    }
}

/// The chart, the numbers of each channel and the notes.
private struct CalibrationResult: View {
    let record: CalibrationRecord
    let isOutdated: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            CalibrationChart(record: record).frame(width: 230, height: 150)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if isOutdated { line("iOS was updated since. Measure again.", colour: .orange) }
                    curve("Red", record.calibration.red)
                    curve("Green", record.calibration.green)
                    curve("Blue", record.calibration.blue)
                    ForEach(record.calibration.notes, id: \.self) { line($0, colour: .yellow) }
                    if let raw = record.rawCheck { line("RAW: \(raw)") }
                    if let date = record.calibration.measuredAt {
                        line("Measured \(date.formatted(date: .abbreviated, time: .shortened))")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: 150)
        }
    }

    private func curve(_ name: String, _ curve: ClipCurve) -> some View {
        let numbers = switch curve {
        case .model(let model, let rms):
            String(format: "+%.2f stops, knee ISO %.0f, error %.4f", model.headroomStops, model.kneeISO, rms)
        case .samples(let samples):
            "\(samples.count) points, no simple curve"
        }
        return line("\(name): \(numbers)", colour: .white)
    }

    private func line(_ text: String, colour: Color = .white.opacity(0.7)) -> some View {
        Text(text).font(.system(size: 13)).monospacedDigit().foregroundStyle(colour)
            .fixedSize(horizontal: false, vertical: true)
    }
}
