import CamCore
import SwiftUI

/// Every kind of video this lens offers on this phone, with what it costs in space. Opens from the timecode and the drawer.
struct ModeSheet: View {
    let model: AppModel
    @State private var storage: ProStorageState?
    @State private var freeDiskBytes: Int64?
    /// RAW, waiting for the answer to its notes.
    @State private var asked: VideoMode?

    var body: some View {
        let snapshot = model.camera.snapshot
        let offers = ModeOffer.list(model.drive.modes(of: snapshot.capabilities))
        Form {
            ForEach(offers) { offer in
                Section { row(offer, current: snapshot.mode?.video) }
            }
            if !offers.isEmpty {
                Section {} footer: {
                    Text("What the \(snapshot.stop.lens.name) camera offers. Stabilization is in the drawer, and RAW has none.")
                }
            }
        }
        .overlay {
            if offers.isEmpty {
                ContentUnavailableView("No video modes", systemImage: "video.slash",
                                       description: Text("The camera hasn't said yet what this lens can record."))
            }
        }
        .task {
            freeDiskBytes = DeviceInfo.freeBytes()
            for await state in model.environment.proStorage.states() { storage = state }
        }
        .rawNotes(model, asked: $asked, use: { model.choose($0) })
    }

    private func row(_ offer: ModeOffer, current: VideoMode?) -> some View {
        let isCurrent = current.map { offer.modes.contains($0) } ?? false
        // The numbers belong to the frame rate that a tap on the line chooses.
        let shown = offer.mode(at: current?.rate ?? model.settings.defaultFrameRate)
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                if let shown { pick(shown) }
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(offer.title).font(.system(size: 17, weight: .semibold))
                        if let shown {
                            Text(details(of: shown))
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let note = shown.note {
                                Text(note)
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    Spacer(minLength: 8)
                    if isCurrent { Image(systemName: "checkmark").foregroundStyle(.yellow) }
                }
                .frame(minHeight: MainLayout.touch)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
            HStack(spacing: 8) {
                ForEach(offer.modes, id: \.self) { mode in
                    ChoiceChip(title: mode.rate.label, isOn: mode == current) { pick(mode) }
                        .accessibilityLabel("\(mode.rate.label) frames a second")
                }
            }
        }
        .monospacedDigit()
        .padding(.vertical, 4)
    }

    private func details(of mode: VideoMode) -> String {
        let start = "\(mode.codec.title) at \(mode.rate.label), "
        guard let storage else { return start + "…" }
        let onDrive = model.drive.isInUse
        return start + mode.spaceText(storage: storage,
                                      freeDiskBytes: onDrive ? model.drive.state.drive?.freeBytes : freeDiskBytes,
                                      measuredBytesPerSecond: model.settings.bytesPerSecond[mode.settingsKey],
                                      onDrive: onDrive)
    }

    private func pick(_ mode: VideoMode) {
        if mode.isRAW, !model.settings.hasReadRAWNotes { asked = mode } else { model.choose(mode) }
    }
}

extension AppModel {
    /// Closes the mode sheet first, because the banner with an error would be under it.
    func choose(_ mode: VideoMode) {
        screen.sheet = nil
        guard !screen.isTakeRunning else { return screen.refuseModeChange() }
        // Also when it seems to be the current one: the snapshot lags behind a switch that is still running, and a camera
        // that failed gets another try.
        // The looks and their editor belong to the mode they were opened in.
        if isPhotoMode { screen.panel = nil }
        // ProRes doesn't go there, so the choice is over.
        if settings.recordPlace == .phone, mode.codec.usesProStorage { settings.recordPlace = .fast }
        if mode.usesAppleLog, mode.codec.usesProStorage { settings.defaultVideoCodec = mode.codec }
        Task { await camera.apply(.video(mode)) }
    }
}
