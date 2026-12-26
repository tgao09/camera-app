import CamCore
import SwiftUI

/// The last photos, large, with everything that can be done to them. Title and Done button come from the sheet around it.
struct PhotoViewer: View {
    let model: AppModel
    /// The best picture of the photo so far.
    @State private var picture: (photo: URL, image: CGImage)?
    /// The one whose trash button was pressed, whatever the viewer shows by then.
    @State private var deleting: SavedPhoto?

    var body: some View {
        let photos = model.photo
        ZStack {
            Color.black
            if let photo = photos.viewed {
                content(photo)
            } else {
                ContentUnavailableView("No photos", systemImage: "photo", description: Text("Take one, and it shows up here."))
            }
        }
        .ignoresSafeArea(edges: .bottom)
        .task { await model.photo.refresh() }
        .alert("That didn’t work", isPresented: Binding(get: { photos.viewerProblem != nil },
                                                        set: { if !$0 { photos.viewerProblem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(photos.viewerProblem ?? "")
        }
    }

    private func content(_ photo: SavedPhoto) -> some View {
        let shown = [model.photo.preview, picture].compactMap { $0 }.first { $0.photo == photo.id }?.image
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                step(to: neighbour(of: photo, by: -1), icon: "chevron.left", label: "Newer photo")
                ZStack {
                    if let shown { ZoomView(image: shown, photo: photo.id) } else { ProgressView().tint(.white) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                step(to: neighbour(of: photo, by: 1), icon: "chevron.right", label: "Older photo")
            }
            VStack(spacing: 4) {
                Text(details(of: photo)).font(.system(size: 13)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                if photo.isRAW {
                    LookStrip(model: model, photo: photo)
                } else {
                    Text("Apple’s finished picture. Looks need a RAW photo.").font(.system(size: 14)).frame(height: MainLayout.touch)
                }
            }
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.top, 4)
            .padding(.bottom, 21)       // free of the home indicator
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarLeading) {
                share(photo)
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = photo }
                    .confirmationDialog("Delete this photo?", isPresented: isDeleting, titleVisibility: .visible, presenting: deleting) { photo in
                        Button("Delete photo", role: .destructive) { Task { await model.photo.delete(photo) } }
                    } message: { _ in
                        Text("The original and the finished picture are deleted for good.")
                    }
            }
        }
        .task(id: PictureKey(photo, isWaiting: model.photo.isWaiting(photo))) { await load(photo) }
    }

    private var isDeleting: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    // MARK: The picture

    /// Changes when there is another file to show.
    private struct PictureKey: Hashable {
        let id: URL
        let finished: PhotoSidecar.Finished?
        let isWaiting: Bool
        init(_ photo: SavedPhoto, isWaiting: Bool) {
            id = photo.id
            finished = photo.sidecar.finished
            self.isWaiting = isWaiting
        }
    }

    /// First the small picture, then the real one.
    private func load(_ photo: SavedPhoto) async {
        let best = photo.finished ?? photo.original
        let isRAW = photo.finished == nil && photo.isRAW
        // After "RAW only", the finished picture must not stay.
        if picture?.photo != photo.id || (isRAW && !photo.sidecar.wantsFinished) {
            let small = await Task.detached(priority: .userInitiated) { PhotoPictures.small(at: best, longSide: 1024) }.value
            guard !Task.isCancelled else { return }
            picture = small.map { (photo.id, $0) }
        }
        // A RAW file that is about to be developed anyway isn't developed twice.
        if isRAW, model.photo.isWaiting(photo) { return }
        guard let large = await model.photo.pictures.large(at: best, isRAW: isRAW), !Task.isCancelled else { return }
        picture = (photo.id, large)
        if photo.finished != nil { model.photo.dropPreview(of: photo.id) }
    }

    private func neighbour(of photo: SavedPhoto, by offset: Int) -> SavedPhoto? {
        let all = model.photo.photos
        guard let index = all.firstIndex(where: { $0.id == photo.id }), all.indices.contains(index + offset) else { return nil }
        return all[index + offset]
    }

    private func step(to photo: SavedPhoto?, icon: String, label: String) -> some View {
        Button { model.photo.viewedID = photo?.id } label: {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: MainLayout.touch)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(photo == nil ? 0 : 1)
        .disabled(photo == nil)
        .accessibilityLabel(label)
    }

    // MARK: Words and files

    /// "1/60, ISO 200, f/1.48. Developing…"
    private func details(of photo: SavedPhoto) -> String {
        let frame = photo.sidecar.frame
        let exposure = "\(DialLabel.time(seconds: frame.shutterSeconds)), ISO \(DialLabel.iso(frame.iso)), \(DialLabel.iris(frame.aperture))"
        if let problem = model.photo.problems[photo.id] { return "\(exposure). \(problem)" }
        if model.photo.finishing.contains(photo.id) { return "\(exposure). Developing…" }
        if model.photo.isWaiting(photo) { return "\(exposure). Waiting to be developed" }
        return exposure
    }

    private func share(_ photo: SavedPhoto) -> some View {
        Menu("Share", systemImage: "square.and.arrow.up") {
            if let finished = photo.finished { ShareLink("Finished photo", item: finished) }
            ShareLink(photo.isRAW ? "RAW file" : "Photo", item: photo.original)
        }
    }
}

/// RAW only, the normal view, and every look.
private struct LookStrip: View {
    let model: AppModel
    let photo: SavedPhoto

    var body: some View {
        let sidecar = photo.sidecar
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                LookChip(name: "RAW only", isActive: !sidecar.wantsFinished) { Task { await model.photo.keepRAWOnly(photo) } }
                LookChip(name: "None", isActive: sidecar.wantsFinished && sidecar.look == nil) { pick(nil) }
                ForEach(model.looks.looks) { look in
                    LookChip(name: look.name, isActive: sidecar.wantsFinished && sidecar.look?.id == look.id,
                             isChanged: model.looks.isChanged(look)) { pick(look) }
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
    }

    private func pick(_ look: Look?) { Task { await model.photo.setLook(look, of: photo) } }
}
