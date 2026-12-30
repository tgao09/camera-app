import CamCore
import SwiftUI

/// Where takes go, in the drawer. Only for video, because photos always stay on the phone.
struct RecordPlaceRow: View {
    let model: AppModel

    var body: some View {
        if let mode = model.camera.snapshot.mode?.video {
            let place = model.drive.place(for: mode)
            VStack(alignment: .leading, spacing: 0) {
                Menu {
                    ForEach(choices, id: \.self) { choice in
                        Button {
                            Task { await model.drive.choose(choice) }
                        } label: {
                            if choice == place { Label(choice.title, systemImage: "checkmark") } else { Text(choice.title) }
                        }
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "externaldrive").font(.system(size: 16)).frame(width: 24)
                        Text("Record to").font(.system(size: 16))
                        Spacer(minLength: 8)
                        Text(value(of: place)).font(.system(size: 14)).foregroundStyle(.white.opacity(0.7))
                    }
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .disabled(model.screen.isTakeRunning)
                if place == .drive, let warning = model.drive.state.drive?.warnings.first {
                    Text(warning.text)
                        .font(.system(size: 13))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 36)
                }
            }
            .opacity(model.screen.isTakeRunning ? 0.35 : 1)
        }
    }

    private var choices: [RecordPlace] {
        model.drive.state.isSupported ? RecordPlace.allCases : [.fast, .phone]
    }

    private func value(of place: RecordPlace) -> String {
        place == .drive ? model.drive.state.drive?.name ?? place.title : place.title
    }
}

/// What iOS says about the connected drive, in Settings.
struct ExternalDriveInfo: View {
    let model: AppModel

    var body: some View {
        if let drive = model.drive.state.drive {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent { Text(space(of: drive)) } label: { SettingsLabel(drive.name, icon: "externaldrive") }
                ForEach(drive.warnings, id: \.self) { warning in
                    Text(warning.text).font(.system(size: 13)).foregroundStyle(.orange)
                }
                if model.drive.state.access == .denied {
                    Text("ProCam may not use it. Allow it in the Settings app.").font(.system(size: 13)).foregroundStyle(.orange)
                }
            }
        }
    }

    private func space(of drive: ExternalDrive) -> String {
        guard let free = drive.freeBytes else { return "Connected" }
        let text = free.formatted(.byteCount(style: .file))
        return drive.totalBytes.map { "\(text) of \($0.formatted(.byteCount(style: .file))) free" } ?? "\(text) free"
    }
}
