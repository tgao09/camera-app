import CamCore
import SwiftUI
import UIKit

/// The one line at the top. It leaves after 6 seconds unless it needs a tap.
struct BannerView: View {
    let banner: BannerModel

    var body: some View {
        if let message = banner.message {
            HStack(spacing: 0) {
                Button { banner.dismiss() } label: {
                    HStack(spacing: 8) {
                        Text(message.text)
                            .font(.system(size: 14, weight: .medium))
                            .lineLimit(2)
                            .minimumScaleFactor(0.93)
                        if message.staysUntilTapped { Image(systemName: "xmark").font(.system(size: 13, weight: .bold)) }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(minHeight: MainLayout.touch)
                    .contentShape(Rectangle())
                }
                .accessibilityHint("Tap to dismiss")
                if let action = message.action {
                    Button {
                        banner.dismiss()
                        action.run()
                    } label: {
                        Text(action.title)
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.yellow)
                            .padding(.trailing, 14)
                            .frame(minHeight: MainLayout.touch)
                            .contentShape(Rectangle())
                    }
                    .fixedSize()
                }
            }
            .buttonStyle(.plain)
            .glassPanel(radius: 22)
            .task(id: message.id) {
                guard !message.staysUntilTapped else { return }
                // Cancelled when a newer message takes the place. That one must stay.
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                banner.dismiss()
            }
        }
    }
}

/// Small lasting facts under the banner.
struct StatusLabels: View {
    let model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            if model.camera.snapshot.layout == .movieFile {
                label("Basic preview", colour: .white)
            }
            // Such a take has no clean copy, so the screen says it all the time.
            if !model.screen.isPhoto, model.takes.bakesLook, let look = model.takes.bakedLook ?? model.looks.active {
                label("Recorded look: \(look.name)", colour: .yellow)
            }
            if model.looks.isComparing { label("Without the look", colour: .white) }
            // The stripes of photo mode show where Apple's small live picture clips, not the sensor.
            if model.screen.isPhoto, model.scopes.showsZebras, !model.scopes.showsFalseColour,
               model.camera.snapshot.phase == .running {
                label("Stripes: preview clip", colour: .white)
            }
            if let text = model.calibration.zebraLabel(for: model) { label(text, colour: .white) }
            if model.screen.isTakeRunning, CameraNotice(model.camera.snapshot) == .tooHot(isCameraOff: false) {
                label("Too hot, the take is being stopped", colour: .red)
            } else if model.camera.snapshot.thermal == .serious {
                label("Phone is hot, preview simplified", colour: .orange)
            }
        }
    }

    private func label(_ text: String, colour: Color) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
            .foregroundStyle(colour)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(.black.opacity(0.35), in: .capsule)
    }
}

struct NoticeCard: View {
    let notice: CameraNotice
    let retry: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 10) {
            if notice == .starting { ProgressView().tint(.white) }
            Text(notice.title).font(.system(size: 17, weight: .semibold))
            if !notice.text.isEmpty {
                Text(notice.text)
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .minimumScaleFactor(0.93)
            }
            switch notice {
            case .noPermission:
                button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            case .failed:
                button("Try again", action: retry)
            case .starting, .interrupted, .tooHot, .unsupported:
                EmptyView()
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        .glassPanel()
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.black)
                .padding(.horizontal, 18)
                .frame(height: MainLayout.touch)
                .background(.yellow, in: .capsule)
        }
        .buttonStyle(.plain)
    }
}
