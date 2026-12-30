import CamCore
import SwiftUI

/// 48 RAW, 48 HEIF and 12 RAW, as far as the lens offers them, behind the pill at the top.
struct PhotoFormatMenu<Label: View>: View {
    let model: AppModel
    @ViewBuilder let label: Label

    var body: some View {
        let offered = model.camera.snapshot.capabilities?.photoModes ?? []
        Menu {
            ForEach(PhotoMode.allCases.filter(offered.contains), id: \.self) { mode in
                Button { Task { await model.photo.apply(mode) } } label: {
                    if model.camera.snapshot.mode == .photo(mode) {
                        SwiftUI.Label(mode.title, systemImage: "checkmark")
                    } else {
                        Text(mode.title)
                    }
                }
            }
        } label: { label }
            .buttonStyle(.plain)
            .accessibilityLabel("Photo format")
            .accessibilityValue(model.camera.snapshot.mode?.shortText ?? "")
            .task(id: model.photo.isDark) { await model.photo.hintAtDarkness() }
    }
}

/// The last photo, beside the shutter. Opens the viewer.
struct PhotoThumbnail: View {
    let model: AppModel

    var body: some View {
        let photo = model.photo
        let isWorking = photo.inProgress > 0 || photo.photos.first.map { photo.finishing.contains($0.id) } == true
        if photo.thumbnail != nil || isWorking {
            Button { model.screen.openPhotos() } label: {
                ZStack {
                    if let image = photo.thumbnail {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                    } else {
                        Color.white.opacity(0.15)
                    }
                    if isWorking { ProgressView().tint(.white) }
                }
                .frame(width: MainLayout.touch, height: MainLayout.touch)
                .clipShape(.rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.6), lineWidth: 1) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // One photo after the first press is still on its way.
            .disabled(photo.photos.isEmpty)
            .sensoryFeedback(.impact(weight: .medium), trigger: photo.inProgress) { old, new in new > old }
            .accessibilityLabel(isWorking ? "Last photo, still being processed" : "Last photo")
        }
    }
}

extension View {
    /// Dims the looks in 48 HEIF. A tap says why.
    func needsRAWPhoto(_ model: AppModel) -> some View { modifier(NeedsRAWPhoto(model: model)) }
}

private struct NeedsRAWPhoto: ViewModifier {
    let model: AppModel

    func body(content: Content) -> some View {
        let reason = model.photo.looksOffReason
        content
            .disabled(reason != nil)
            .opacity(reason == nil ? 1 : 0.35)
            .overlay {
                if let reason {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { model.banner.show(reason) }
                        .accessibilityLabel(reason)
                }
            }
    }
}
