import AVFoundation
import CamCore
import SwiftUI
import UIKit

/// One take in full screen.
struct TakePlayerScreen: View {
    let model: AppModel
    let take: LibraryTake
    /// Made once the screen is there. SwiftUI makes this view more often than it shows it.
    @State private var player: TakePlayer?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let player { PlayerControls(model: model, player: player) }
        }
        .preferredColorScheme(.dark)
        .persistentSystemOverlays(.hidden)
        .onAppear { if player == nil { player = TakePlayer(take: take, environment: model.environment) } }
    }
}

/// The picture with the controls over it. A tap hides them.
private struct PlayerControls: View {
    let model: AppModel
    let player: TakePlayer
    @State private var showsControls = true
    @State private var showsLooks = false
    @State private var exported: LibraryTake?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Group {
                if let renderer = player.renderer {
                    TakePicture(renderer: renderer, turn: player.turn, onProblem: { [player] in player.show($0) })
                } else {
                    StretchedPicture(player: player)
                }
            }
            .ignoresSafeArea()
            .accessibilityHidden(true)
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { showsControls.toggle() } }
                .accessibilityLabel(showsControls ? "Hide controls" : "Show controls")
                .accessibilityAddTraits(.isButton)
            if let problem = player.problem {
                Text(problem)
                    .multilineTextAlignment(.center)
                    .padding(16)
                    .background(.black.opacity(0.75), in: .rect(cornerRadius: 18))
                    .frame(maxWidth: 380)
            }
            if showsControls { controls }
        }
        .foregroundStyle(.white)
        .task { await player.open() }
        .onDisappear { player.close() }
        .sheet(item: $exported) { MakeCopyScreen(model: model, take: $0) }
    }

    /// The take with the look it has now, which the library may not know yet.
    private var current: LibraryTake {
        var take = player.take
        take.plan?.look = player.look
        return take
    }

    private func keep(_ look: Look?) {
        Task {
            do { try await model.takes.setLook(look, of: player.take) } catch { player.show(error.localizedDescription) }
        }
    }

    private var controls: some View {
        VStack {
            HStack {
                iconButton("xmark", label: "Close") { dismiss() }
                VStack(alignment: .leading) {
                    Text(player.take.title).font(.system(size: 15, weight: .medium)).lineLimit(1)
                    Text(current.facts).font(.system(size: 13)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                Spacer()
                if player.renderer != nil {
                    iconButton("camera.filters", label: "Look for the preview and for exports") { withAnimation { showsLooks.toggle() } }
                }
                if player.take.isCleanTake {
                    iconButton("square.and.arrow.down.on.square", label: "Export") { exported = current }
                }
                ShareLink(item: player.take.movie) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: MainLayout.touch, height: MainLayout.touch)
                        .background(.black.opacity(0.35), in: .circle)
                }
                .accessibilityLabel(player.take.isCleanTake ? "Share the original" : "Share this export")
            }
            Spacer()
            if showsLooks {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Only how it looks here and in a graded export. The recorded file stays Log 2.")
                        .font(.system(size: 13)).foregroundStyle(.white.opacity(0.75))
                    LookTray(looks: model.looks.looks(with: player.take.plan?.look), look: player.look) { look, isFinal in
                        player.show(look)
                        if isFinal { keep(look) }
                    }
                }
                .padding(10)
                .background(.black.opacity(0.55), in: .rect(cornerRadius: 16))
            }
            HStack(spacing: 12) {
                iconButton(player.isPlaying ? "pause.fill" : "play.fill", label: player.isPlaying ? "Pause" : "Play") {
                    player.togglePlay()
                }
                Text(TakeLength.text(player.seconds))
                Slider(value: Binding(get: { min(player.seconds, end) }, set: { player.seek(to: $0) }), in: 0...end)
                    .tint(.yellow)
                    .accessibilityLabel("Position")
                Text(TakeLength.text(player.duration))
            }
            .font(.system(size: 14))
            .monospacedDigit()
            .padding(.horizontal, 12)
            .background(.black.opacity(0.35), in: .capsule)
        }
        .padding(12)
    }

    /// A slider needs a range that isn't empty.
    private var end: Double { max(player.duration, 0.1) }

    private func iconButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: MainLayout.touch, height: MainLayout.touch)
                .background(.black.opacity(0.35), in: .circle)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Apple's own picture. Only a clean take still needs stretching: a finished copy of an anamorphic one already is.
private struct StretchedPicture: View {
    let player: TakePlayer

    var body: some View {
        let factor = player.take.isCleanTake ? player.take.plan?.playerStretch ?? 1 : 1
        // The lens squeezes along the sensor's width, which stands upright when the phone did.
        let isSideways = Int((player.turn / 90).rounded()) % 2 != 0
        let x = isSideways ? 1 : factor, y = isSideways ? factor : 1
        GeometryReader { space in
            // Narrower first, so that the stretched picture just fits.
            PlainPicture(player: player.player)
                .frame(width: space.size.width / x, height: space.size.height / y)
                .scaleEffect(x: x, y: y)
                .position(x: space.size.width / 2, y: space.size.height / 2)
        }
    }
}

/// Without controls.
private struct PlainPicture: UIViewRepresentable {
    let player: AVPlayer

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
    }

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        (view.layer as? AVPlayerLayer)?.player = player
        return view
    }
    func updateUIView(_ view: PlayerView, context: Context) {}
}

/// Our renderer's picture, turned the way the phone was held.
private struct TakePicture: UIViewRepresentable {
    let renderer: PreviewRenderer
    let turn: Double
    let onProblem: @MainActor (String) -> Void

    func makeUIView(context: Context) -> TakeUIView { TakeUIView(renderer: renderer) }

    func updateUIView(_ view: TakeUIView, context: Context) {
        view.onProblem = onProblem
        view.turn = turn
    }

    static func dismantleUIView(_ view: TakeUIView, coordinator: ()) { view.close() }
}

private final class TakeUIView: UIView {
    var onProblem: @MainActor (String) -> Void = { _ in }
    var turn = 0.0 { didSet { if turn != oldValue { setNeedsLayout() } } }

    private let renderer: PreviewRenderer
    private let metalLayer = CAMetalLayer()

    init(renderer: PreviewRenderer) {
        self.renderer = renderer
        super.init(frame: .zero)
        backgroundColor = .black
        metalLayer.device = GPU.device
        metalLayer.pixelFormat = PreviewRenderer.drawableFormat
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        metalLayer.framebufferOnly = true
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.isOpaque = true
        layer.addSublayer(metalLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func close() { renderer.detach(metalLayer) }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !bounds.isEmpty else { return }
        let isSideways = Int((turn / 90).rounded()) % 2 != 0
        let size = isSideways ? CGSize(width: bounds.height, height: bounds.width) : bounds.size
        let area = PreviewArea(size: size, scale: max(1, traitCollection.displayScale))
        // Without this, the layer glides to its new size.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.bounds = CGRect(origin: .zero, size: size)
        metalLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        metalLayer.setAffineTransform(CGAffineTransform(rotationAngle: turn * .pi / 180))
        metalLayer.contentsScale = area.scale
        metalLayer.drawableSize = area.pixelSize
        CATransaction.commit()
        renderer.attach(PreviewSurface(layer: metalLayer, area: area, notify: { [weak self] event in
            guard case .problem(let text) = event else { return }
            Task { @MainActor [weak self] in self?.onProblem(text) }
        }))
    }
}
