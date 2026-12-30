import CamCore
import SwiftUI

/// The photos one by one over the whole screen. A tap hides everything but the picture, a swipe goes to the next one.
/// The Done button comes from the sheet around it.
struct PhotoViewer: View {
    let model: AppModel
    @State private var showsControls = true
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
        .ignoresSafeArea()
        .navigationTitle(photos.viewed.map { "\(TakeName(fileName: $0.sidecar.fileName)?.stem ?? "Photo"), \($0.sidecar.mode.title)" } ?? "Photos")
        .toolbar(showsControls ? .visible : .hidden, for: .navigationBar)
        .toolbarBackground(.hidden, for: .navigationBar)
        .statusBarHidden(!showsControls)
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
        let newer = neighbour(of: photo, by: -1), older = neighbour(of: photo, by: 1)
        return ZStack {
            if let shown {
                ZoomView(image: shown, photo: photo.id, onTap: { withAnimation(.easeOut(duration: 0.2)) { showsControls.toggle() } },
                         onSwipe: { forward in if let next = forward ? older : newer { model.photo.viewedID = next.id } })
            } else {
                ProgressView().tint(.white)
            }
            if showsControls {
                HStack {
                    step(to: newer, icon: "chevron.left", label: "Newer photo")
                    Spacer()
                    step(to: older, icon: "chevron.right", label: "Older photo")
                }
                .padding(.horizontal, 8)
                VStack(spacing: 6) {
                    Spacer()
                    controls(photo)
                }
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarLeading) {
                if model.screen.sheet == .photos {
                    Button("Library", systemImage: "square.grid.2x2") { model.screen.sheet = .library }
                }
                share(photo)
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = photo }
                    .confirmationDialog("Delete this photo?", isPresented: isDeleting, titleVisibility: .visible, presenting: deleting) { photo in
                        Button("Delete photo", role: .destructive) { Task { await model.photo.delete(photo) } }
                    } message: { _ in
                        Text("The original and its export are deleted for good.")
                    }
            }
        }
        .task(id: PictureKey(photo, isWaiting: model.photo.isWaiting(photo))) { await load(photo) }
    }

    private func controls(_ photo: SavedPhoto) -> some View {
        VStack(spacing: 4) {
            Text(details(of: photo)).font(.system(size: 13)).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
            if photo.isRAW {
                LookTray(looks: model.looks.looks(with: photo.sidecar.look), look: photo.sidecar.look,
                         keepsRAWOnly: (!photo.sidecar.wantsFinished, { Task { await model.photo.keepRAWOnly(photo) } })) { look, isFinal in
                    // Developing takes seconds, so it starts when the finger has let go.
                    if isFinal { Task { await model.photo.setLook(look, of: photo) } }
                }
                .id(photo.id)
                crops(photo)
            } else {
                Text("Apple’s finished picture. Looks need a RAW photo.").font(.system(size: 14)).frame(height: MainLayout.touch)
            }
        }
        .monospacedDigit()
        .foregroundStyle(.white)
        .padding(10)
        .background(.black.opacity(0.55), in: .rect(cornerRadius: 16))
        .padding(.horizontal, 64)       // free of the Dynamic Island
        .padding(.bottom, 21)           // and of the home indicator
    }

    /// The export's shape. One tap each, as in the camera.
    private func crops(_ photo: SavedPhoto) -> some View {
        let framing = photo.sidecar.framing ?? .none
        return HStack(spacing: 6) {
            Text("Crop").font(.system(size: 13)).foregroundStyle(.white.opacity(0.8))
            ForEach([FramingGuide.none] + FramingGuide.choices, id: \.self) { choice in
                ChoiceChip(title: choice == .none ? "Full" : choice.label(isUpright: photo.sidecar.turn?.isUpright ?? false), isOn: framing == choice) {
                    Task { await model.photo.setFraming(choice, of: photo) }
                }
            }
            Spacer(minLength: 0)
        }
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
                .frame(width: MainLayout.touch, height: MainLayout.touch)
                .background(.black.opacity(0.4), in: .circle)
                .contentShape(Circle())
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
            if let finished = photo.finished { ShareLink("Export with the look", item: finished) }
            ShareLink(photo.isRAW ? "RAW file, for Lightroom" : "Photo", item: photo.original)
        }
    }
}
