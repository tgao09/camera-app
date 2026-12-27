import CamCore
import SwiftUI

/// The library in the drawer. It reads and moves files, and nothing may do that while the camera writes one.
struct LibraryRow: View {
    let model: AppModel

    var body: some View {
        DrawerRow(model: model, title: "Library", icon: "photo.on.rectangle.angled") {
            if model.screen.isTakeRunning {
                model.banner.show("The library opens after the take.")
            } else {
                model.screen.sheet = .library
            }
        }
        .opacity(model.screen.isTakeRunning ? 0.35 : 1)
    }
}

/// What helps when recording is off, under the reason. At most two buttons fit side by side.
struct BlockedActions: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 6) {
            if model.takes.isRefilling {
                ProgressView().tint(.white).frame(height: MainLayout.touch).accessibilityLabel("Refilling")
            } else {
                ForEach(model.takes.fixes.prefix(2), id: \.self) { fix in button(for: fix) }
            }
        }
    }

    @ViewBuilder private func button(for fix: RecordGate.Fix) -> some View {
        switch fix {
        case .wait:
            ProgressView().tint(.white).frame(height: MainLayout.touch)
        case .refill:
            button("Refill now") { Task { await model.takes.refillByHand() } }
        case .openSettings:
            button("Open Settings") { model.takes.openStorageSettings() }
        case .recordHEVC:
            button("Record HEVC", label: "Record HEVC instead") { Task { await model.takes.recordHEVC() } }
        case .recordToPhone:
            button("Record to phone") { Task { await model.drive.chooseInsidePhone() } }
        case .freeUpSpace:
            button("Open library") { model.screen.sheet = .library }
        }
    }

    private func button(_ title: String, label: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity, minHeight: MainLayout.touch)
                .background(.yellow, in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label ?? title)
    }
}
