import CamCore
import SwiftUI

/// Timecode, mode and time left, top left. A tap opens the mode sheet.
struct TakeInfo: View {
    let model: AppModel

    var body: some View {
        Button { model.screen.openModes() } label: {
            VStack(alignment: .leading, spacing: 1) {
                if !model.screen.isPhoto {
                    RunningTimecode(status: model.takes.status, rate: rate)
                }
                if let mode = model.camera.snapshot.mode {
                    Text(mode.shortText).font(.system(size: 13, weight: .medium))
                }
                if !model.screen.isPhoto, let left = TimeLeft(seconds: model.takes.secondsLeft) {
                    Text(left.text)
                        .font(.system(size: 13))
                        .foregroundStyle(colour(of: left.level))
                }
            }
            .lineLimit(1)
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: MainLayout.touch, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(!isEmptySlot(MainSlots.modes(model)))
    }

    private var rate: FrameRate {
        if case .video(let mode) = model.camera.snapshot.mode { mode.rate } else { .fps24 }
    }

    private func colour(of level: TimeLeft.Level) -> Color {
        switch level {
        case .plenty: .white.opacity(0.8)
        case .low: .orange
        case .almostGone: .red
        }
    }
}

/// The recorder reports a few times a second. In between, the frames are counted on, so the digits run smoothly.
/// When the reports stop, the digits stop half a second later: they never claim frames that aren't there.
private struct RunningTimecode: View {
    let status: RecorderStatus
    let rate: FrameRate
    @State private var reportedAt = Date.now

    private var seconds: Double? { if case .recording(let seconds, _) = status { seconds } else { nil } }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / max(rate.value, 1), paused: seconds == nil)) { context in
            let extra = min(max(context.date.timeIntervalSince(reportedAt), 0), 0.5)
            let shown = seconds.map { $0 + extra } ?? 0
            Text(timecode(frames: Int(shown * rate.value), rate: rate))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(seconds == nil ? Color.white : Color.red)
        }
        .onChange(of: seconds, initial: true) { reportedAt = .now }
        .accessibilityLabel(seconds == nil ? "Not recording" : "Recording")
    }
}

/// 13, 24, 48, 100, 200 on the left edge.
struct LensRail: View {
    let model: AppModel

    var body: some View {
        let snapshot = model.camera.snapshot
        VStack(spacing: 0) {
            ForEach(FocalStop.allCases, id: \.self) { stop in
                let isActive = stop == snapshot.stop
                let isOff = lensBlockReason(stop, current: snapshot.stop, mode: snapshot.mode,
                                            isRecording: model.screen.isTakeRunning) != nil
                // Not `disabled`, because a tap on a dimmed one says why it is off.
                Button { model.screen.select(stop) } label: {
                    Text("\(stop.rawValue)")
                        .font(.system(size: 15, weight: isActive ? .bold : .medium))
                        .monospacedDigit()
                        .foregroundStyle(isActive ? .yellow : .white)
                        .frame(width: 36, height: 36)
                        .overlay { if isActive { Circle().strokeBorder(.yellow, lineWidth: 1.5) } }
                        .frame(width: MainLayout.touch, height: MainLayout.touch)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(isOff ? 0.35 : 1)
                .accessibilityLabel("\(stop.rawValue) millimeters")
                .accessibilityAddTraits(isActive ? .isSelected : [])
            }
        }
    }
}

/// Video or Photo, above the record button.
struct ModeSwitch: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            half("Video", isActive: !model.screen.isPhoto) { model.screen.show(photo: false) }
            half("Photo", isActive: model.screen.isPhoto) { model.screen.show(photo: true) }
        }
        .opacity(model.screen.isTakeRunning ? 0.35 : 1)
    }

    private func half(_ title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: isActive ? .bold : .medium))
                .foregroundStyle(isActive ? .yellow : .white)
                .frame(width: MainLayout.columnWidth / 2, height: MainLayout.touch)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// Red disc, rounded square while recording, spinner while the file is being closed. A white ring in Photo.
struct RecordButton: View {
    let model: AppModel

    var body: some View {
        let state = model.screen.recordState
        Button { model.screen.pressRecord() } label: {
            ZStack {
                if isBaking { FilmStripRing() } else { Circle().strokeBorder(.white, lineWidth: 4) }
                switch state {
                case .busy:
                    ProgressView().controlSize(.large).tint(.white)
                case .ready, .recording, .blocked:
                    if model.screen.isPhoto {
                        Circle().fill(.white).padding(8)
                    } else {
                        let isRecording = state == .recording
                        let side = isRecording ? 30.0 : isBaking ? 50 : 56
                        RoundedRectangle(cornerRadius: isRecording ? 7 : side / 2)
                            .fill(.red)
                            .frame(width: side, height: side)
                            .animation(.snappy(duration: 0.2), value: isRecording)
                    }
                }
            }
            .frame(width: MainLayout.recordSize, height: MainLayout.recordSize)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        // Dimmed but not disabled when blocked: a tap says why.
        .opacity(isBlocked(state) ? 0.35 : 1)
        .allowsHitTesting(state != .busy)
        .accessibilityLabel(label(for: state))
        // The feedbacks called `.start` and `.stop` only play on a watch.
        .sensoryFeedback(trigger: isCapturing) { _, isCapturing in
            isCapturing ? .impact(weight: .heavy) : .impact(weight: .medium)
        }
    }

    private var isBaking: Bool { !model.screen.isPhoto && model.takes.bakesLook }
    private var isCapturing: Bool { if case .recording = model.takes.status { true } else { false } }

    private func isBlocked(_ state: MainScreenModel.RecordState) -> Bool {
        if case .blocked = state { true } else { false }
    }

    private func label(for state: MainScreenModel.RecordState) -> String {
        switch state {
        case .ready: model.screen.isPhoto ? "Take a photo" : isBaking ? "Record with the look in the file" : "Record"
        case .recording: "Stop recording"
        case .busy: "Working"
        case .blocked(let reason): reason
        }
    }
}

/// Why recording is off, beside the button, with room for what to do about it.
struct BlockedReason: View {
    let model: AppModel

    var body: some View {
        if !model.screen.isPhoto, !model.screen.isTakeRunning, CameraNotice(model.camera.snapshot) == nil,
           let reason = model.takes.blockedReason {
            VStack(alignment: .trailing, spacing: 4) {
                Text(reason)
                    .font(.system(size: 13, weight: .medium))
                    .multilineTextAlignment(.trailing)
                    .lineLimit(2)
                MainSlots.blockedActions(model)
            }
            .foregroundStyle(.white)
            .padding(8)
            .background(.black.opacity(0.6), in: .rect(cornerRadius: 12))
        }
    }
}
