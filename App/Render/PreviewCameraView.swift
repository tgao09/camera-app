import AVFoundation
import CamCore
import QuartzCore
import SwiftUI
import UIKit

/// The live picture. It fits itself into the space it gets, with black around it.
struct CameraView: View {
    let model: AppModel
    /// The picture's rectangle in points of this view, whenever it changes. Taps and guides need it.
    var onPictureRect: @MainActor (CGRect) -> Void = { _ in }

    var body: some View {
        CameraPicture(renderer: model.environment.preview as? PreviewRenderer,
                      source: model.environment.camera.previewSource,
                      showsBasicPreview: model.camera.snapshot.layout == .movieFile,
                      thermal: model.camera.snapshot.thermal,
                      desqueeze: model.desqueeze,
                      onPictureRect: onPictureRect,
                      onProblem: { [banner = model.banner] in banner.show($0) })
    }
}

private struct CameraPicture: UIViewRepresentable {
    let renderer: PreviewRenderer?      // nil in tests with a fake preview
    let source: any CameraPreviewSource
    let showsBasicPreview: Bool
    let thermal: ThermalLevel
    let desqueeze: Double
    let onPictureRect: @MainActor (CGRect) -> Void
    let onProblem: @MainActor (String) -> Void

    func makeUIView(context: Context) -> CameraUIView { CameraUIView(renderer: renderer, source: source) }

    func updateUIView(_ view: CameraUIView, context: Context) {
        renderer?.setThermal(thermal)
        view.onPictureRect = onPictureRect
        view.onProblem = onProblem
        view.show(basicPreview: showsBasicPreview, desqueeze: desqueeze)
    }

    static func dismantleUIView(_ view: CameraUIView, coordinator: ()) { view.close() }
}

/// Holds our Metal layer, or Apple's preview layer while the `movieFile` layout sends no frames.
final class CameraUIView: UIView {
    var onPictureRect: @MainActor (CGRect) -> Void = { _ in }
    var onProblem: @MainActor (String) -> Void = { _ in }

    private let renderer: PreviewRenderer?
    private let source: any CameraPreviewSource
    private let metalLayer = CAMetalLayer()
    private var basicLayer: AVCaptureVideoPreviewLayer?
    private var testPicture: UIImageView?
    private var desqueeze = 1.0
    private var lastRect: CGRect?
    private var watcher: Task<Void, Never>?

    init(renderer: PreviewRenderer?, source: any CameraPreviewSource) {
        self.renderer = renderer
        self.source = source
        super.init(frame: .zero)
        backgroundColor = .black
        metalLayer.device = GPU.device
        metalLayer.pixelFormat = PreviewRenderer.drawableFormat
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        metalLayer.framebufferOnly = true
        metalLayer.maximumDrawableCount = 3
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.isOpaque = true
        layer.addSublayer(metalLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func show(basicPreview: Bool, desqueeze: Double) {
        self.desqueeze = desqueeze
        if basicPreview, basicLayer == nil {
            let made = AVCaptureVideoPreviewLayer()
            made.videoGravity = .resizeAspect
            layer.addSublayer(made)
            source.attach(to: made)
            basicLayer = made
            renderer?.detach(metalLayer)
        } else if !basicPreview {
            removeBasicLayer()
        }
        metalLayer.isHidden = basicPreview
        testPicture?.isHidden = basicPreview
        setNeedsLayout()
    }

    func close() {
        watcher?.cancel()
        watcher = nil
        renderer?.detach(metalLayer)
        removeBasicLayer()
    }

    private func removeBasicLayer() {
        guard let old = basicLayer else { return }
        source.detach(from: old)
        old.removeFromSuperlayer()
        basicLayer = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        watcher?.cancel()
        watcher = nil
        guard window != nil else {
            renderer?.detach(metalLayer)
            return
        }
        // Nothing tells a view that the phone was turned by 180 degrees, because its size stays the same. Apple's
        // preview layer doesn't say either when its picture changes shape. So look five times a second.
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                await self?.refreshTestPicture()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        refresh()
    }

    private var area: PreviewArea {
        PreviewArea(size: bounds.size, scale: max(1, traitCollection.displayScale),
                    isUpsideDown: window?.windowScene?.effectiveGeometry.interfaceOrientation == .landscapeLeft)
    }

    private func refresh() {
        guard window != nil, !bounds.isEmpty else { return }
        let area = self.area
        // Without this, layers glide to their new size.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if let basicLayer {
            // The layer keeps the picture's shape by itself. Made narrower first and then stretched, it fits an anamorphic one.
            let box = CGRect(x: 0, y: 0, width: bounds.width / desqueeze, height: bounds.height)
            let centre = CGPoint(x: bounds.midX, y: bounds.midY)
            let stretch = CGAffineTransform(scaleX: desqueeze, y: 1)
            if basicLayer.bounds != box { basicLayer.bounds = box }
            if basicLayer.position != centre { basicLayer.position = centre }
            if basicLayer.affineTransform() != stretch { basicLayer.setAffineTransform(stretch) }
            let angle: CGFloat = area.isUpsideDown ? 180 : 0
            if let connection = basicLayer.connection, connection.videoRotationAngle != angle,
               connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
            let picture = basicLayer.layerRectConverted(fromMetadataOutputRect: CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !picture.isEmpty, !picture.isInfinite else { return }     // until its session runs
            publish(basicLayer.convert(picture, to: layer))
            return
        }
        if metalLayer.frame != bounds { metalLayer.frame = bounds }
        if metalLayer.contentsScale != area.scale { metalLayer.contentsScale = area.scale }
        if metalLayer.drawableSize != area.pixelSize { metalLayer.drawableSize = area.pixelSize }
        guard let renderer else { return }
        renderer.attach(PreviewSurface(layer: metalLayer, area: area, notify: { [weak self] event in
            Task { @MainActor [weak self] in self?.receive(event) }
        }))
        if let frame = renderer.frameSize {
            publish(PreviewFit.rect(frame: frame, desqueeze: desqueeze, in: area.size, scale: area.scale))
        }
    }

    private func receive(_ event: PreviewEvent) {
        switch event {
        case .frameSize: refresh()
        case .problem(let text): onProblem(text)
        }
    }

    private func publish(_ rect: CGRect) {
        // Apple's layer answers with an empty or endless rectangle until its session runs.
        guard !rect.isEmpty, !rect.isInfinite, rect != lastRect,
              [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite) else { return }
        lastRect = rect
        onPictureRect(rect)
    }

    /// Screenshots in tests can't see Metal layers, so they get the same picture as an image on top.
    private func refreshTestPicture() async {
        guard PreviewRenderer.isRunningTests, let renderer, basicLayer == nil, !bounds.isEmpty,
              let image = await renderer.newestPicture(area: area) else { return }
        let view = testPicture ?? UIImageView()
        if testPicture == nil {
            view.contentMode = .scaleToFill
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(view)
            testPicture = view
        }
        view.frame = bounds
        view.image = image
    }
}
