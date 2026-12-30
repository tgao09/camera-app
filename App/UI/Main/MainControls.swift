import CamCore
import SwiftUI

/// The format, or the timecode during a take. The time left joins it only when it gets short. A tap opens the formats.
struct TakeInfo: View {
    let model: AppModel

    var body: some View {
        Group {
            if model.screen.isClean, !isRunning, !isShort {
                EmptyView()
            } else if model.screen.isPhoto {
                PhotoFormatMenu(model: model) { pill }
            } else {
                Button { model.screen.openModes() } label: { pill }
                    .buttonStyle(.plain)
            }
        }
        .fixedSize()
    }

    private var pill: some View {
        HStack(spacing: 10) {
            if isRunning {
                RunningTimecode(status: model.takes.status, rate: rate)
            } else if let mode = model.camera.snapshot.mode {
                Text(mode.shortText).font(.system(size: 13, weight: .medium))
            }
            if !model.screen.isPhoto, let left = TimeLeft(seconds: model.takes.secondsLeft), left.level != .plenty {
                Text(left.text)
                    .font(.system(size: 13))
                    .foregroundStyle(colour(of: left.level))
            }
            if !isRunning { Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).opacity(0.7) }
        }
        .lineLimit(1)
        .monospacedDigit()
        .foregroundStyle(.white)
        .padding(.leading, isRunning ? 6 : 14)
        .padding(.trailing, isRunning && !isShort ? 6 : 14)
        .frame(minHeight: 36)
        .glassButton(in: Capsule())
        .frame(minHeight: MainLayout.touch)
        .contentShape(Rectangle())
    }

    private var isRunning: Bool { !model.screen.isPhoto && model.screen.isTakeRunning }
    private var isShort: Bool { !model.screen.isPhoto && TimeLeft(seconds: model.takes.secondsLeft)?.level ?? .plenty != .plenty }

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
                .font(.system(size: 17, weight: .semibold))
                .padding(.horizontal, 8)
                .frame(height: 26)
                // As in Apple's camera: red behind the time means that it records.
                .background(seconds == nil ? Color.clear : Color.red, in: .capsule)
        }
        .onChange(of: seconds, initial: true) { reportedAt = .now }
        .accessibilityLabel(seconds == nil ? "Not recording" : "Recording")
    }
}

/// 13, 24, 48, 100, 200 beside the shutter.
struct LensRail: View {
    let model: AppModel
    let isUpright: Bool

    var body: some View {
        let snapshot = model.camera.snapshot
        let stack = isUpright ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        stack {
            ForEach(stops, id: \.self) { stop in
                let isActive = stop == snapshot.stop
                let isOff = lensBlockReason(stop, current: snapshot.stop, mode: snapshot.mode,
                                            isRecording: model.screen.isTakeRunning) != nil
                // Not `disabled`, because a tap on a dimmed one says why it is off.
                Button { model.screen.select(stop) } label: {
                    Text("\(stop.rawValue)")
                        .font(.system(size: isActive ? 15 : 14, weight: isActive ? .bold : .medium))
                        .monospacedDigit()
                        .foregroundStyle(isActive ? .yellow : .white)
                        .frame(width: 36, height: 36)
                        .selection(isActive, in: Circle())
                        .frame(width: MainLayout.touch, height: MainLayout.touch)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(isOff ? 0.35 : 1)
                .accessibilityLabel("\(stop.rawValue) millimeters")
                .accessibilityAddTraits(isActive ? .isSelected : [])
            }
        }
        .glassBacking(in: Capsule())
        .animation(.snappy(duration: 0.2), value: snapshot.stop)
    }

    /// During a take only the ones it can still go to.
    private var stops: [FocalStop] {
        let snapshot = model.camera.snapshot
        guard model.screen.isTakeRunning else { return FocalStop.allCases }
        return FocalStop.allCases.filter {
            lensBlockReason($0, current: snapshot.stop, mode: snapshot.mode, isRecording: true) == nil
        }
    }
}

/// Video or Photo: under the shutter when the phone is upright, above it in landscape.
struct ModeSwitch: View {
    let model: AppModel
    let isUpright: Bool

    var body: some View {
        let stack = isUpright ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        stack {
            half("Video", isActive: !model.screen.isPhoto) { model.screen.show(photo: false) }
            half("Photo", isActive: model.screen.isPhoto) { model.screen.show(photo: true) }
        }
        .glassBacking(in: .rect(cornerRadius: MainLayout.touch / 2))
        .animation(.snappy(duration: 0.2), value: model.screen.isPhoto)
    }

    private func half(_ title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(isActive ? .yellow : .white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .selection(isActive, in: Capsule())
                .padding(4)
                .frame(height: MainLayout.touch)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// Hides the controls. While they are hidden it is only a faint sign in the same place, so that the way back can be found.
struct CleanViewButton: View {
    let screen: MainScreenModel
    let closeDial: () -> Void

    var body: some View {
        Group {
            if screen.isClean {
                Button { screen.toggleClean() } label: {
                    Image(systemName: "eye")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.white.opacity(0.45))
                        .shadow(color: .black.opacity(0.6), radius: 2)      // or it is lost on a bright sky
                        .frame(width: MainLayout.touch, height: MainLayout.touch)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show the controls")
            } else {
                GlassIconButton(icon: "eye.slash", label: "Hide the controls") {
                    closeDial()
                    screen.toggleClean()
                }
            }
        }
        .sensoryFeedback(.selection, trigger: screen.isClean)
    }
}

/// The last photo in photo mode, otherwise a symbol. Both open what was shot.
struct LibraryButton: View {
    let model: AppModel

    var body: some View {
        if model.screen.isPhoto, model.photo.thumbnail != nil || model.photo.inProgress > 0 {
            PhotoThumbnail(model: model)
        } else {
            GlassIconButton(icon: "photo.on.rectangle.angled", label: "Library") { model.screen.openLibrary() }
        }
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
            .padding(12)
            .glassPanel(radius: 20)
        }
    }
}
