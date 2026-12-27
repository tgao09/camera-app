import CamCore
import SwiftUI

/// 48 RAW, 48 HEIF and 12 RAW above the shutter, as far as the lens offers them.
struct PhotoStrip: View {
    let model: AppModel

    var body: some View {
        let offered = model.camera.snapshot.capabilities?.photoModes ?? []
        HStack(spacing: 0) {
            ForEach(PhotoMode.allCases.filter(offered.contains), id: \.self) { mode in
                let isActive = model.camera.snapshot.mode == .photo(mode)
                Button { Task { await model.photo.apply(mode) } } label: {
                    Text(mode.title)
                        .font(.system(size: 14, weight: isActive ? .bold : .medium))
                        .monospacedDigit()
                        .foregroundStyle(isActive ? .yellow : .white)
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .frame(height: MainLayout.touch)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isActive ? .isSelected : [])
            }
        }
        .fixedSize()        // `MainLayout.photoStrip` has room for all three
        // Wider than the black side bar, so a part of it is always on the picture.
        .controlBacking(true)
        .task(id: model.photo.isDark) { await model.photo.hintAtDarkness() }
    }
}

/// The last photo, under the looks button. Opens the viewer.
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
                .frame(width: 58, height: MainLayout.touch)
                .clipShape(.rect(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.6), lineWidth: 1) }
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

/// The way to the photos in the drawer, while in photo mode.
struct PhotosRow: View {
    let model: AppModel

    var body: some View {
        if model.screen.isPhoto {
            DrawerRow(model: model, title: "Photos", icon: "photo.on.rectangle") { model.screen.openPhotos() }
        }
    }
}

/// In Settings.
struct PhotoSettingsRow: View {
    let model: AppModel

    var body: some View {
        @Bindable var settings = model.settings
        Toggle("Export every RAW photo with its look", isOn: $settings.finishesPhotos)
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
