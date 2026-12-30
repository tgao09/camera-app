import CamCore
import SwiftUI
import UIKit

/// Takes taps and holds on the picture, and draws the focus box with its brightness slider.
struct FocusLayer: View {
    let model: AppModel
    let layout: MainLayout

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .gesture(PictureTap { focus(at: $0, holds: false) })
                .gesture(PictureHold { hold(at: $0, isDown: $1) })
                .accessibilityLabel("Picture")
                .accessibilityHint(comparesLooks ? "Hold to see it without the look" : "Tap to focus there, hold to lock the focus")
                .placed(layout.picture)
            if let box = model.screen.focus.box {
                let centre = CGPoint(x: layout.picture.minX + box.place.x * layout.picture.width,
                                     y: layout.picture.minY + box.place.y * layout.picture.height)
                FocusBox(isLocked: box.isLocked)
                    .position(centre)
                    .allowsHitTesting(false)
                if !model.camera.snapshot.exposure.isFullyManual {
                    BrightnessSlider(model: model).placed(layout.focusSlider(besideBoxAt: centre, isPhoto: model.screen.isPhoto))
                }
            }
        }
        .onChange(of: model.camera.snapshot.focus) { _, request in model.screen.focus.focusChanged(to: request) }
        .onChange(of: model.camera.snapshot.stop) { model.screen.focus.clear() }
        .onChange(of: model.camera.snapshot.mode) { model.screen.focus.clear() }
        // The box would stay at its place on the screen, and the picture under it has turned.
        .onChange(of: layout.screen.width > layout.screen.height) { model.screen.focus.clear() }
        // The finger may still be down when the layer goes away.
        .onDisappear { model.looks.isComparing = false }
    }

    /// While the looks are open, a hold compares with the normal view instead of locking the focus.
    private var comparesLooks: Bool {
        model.screen.panel != nil && model.looks.active != nil && model.photo.looksOffReason == nil
            && model.takes.bakedLook == nil                     // the strip is hidden then
            && model.camera.snapshot.layout != .movieFile      // the basic preview shows no look
    }

    private func hold(at point: CGPoint, isDown: Bool) {
        if isDown, comparesLooks {
            model.looks.isComparing = true
        } else {
            model.looks.isComparing = false
            if isDown { focus(at: point, holds: true) }
        }
    }

    /// `point` is inside the picture's own view.
    private func focus(at point: CGPoint, holds: Bool) {
        guard model.camera.snapshot.phase == .running else { return }
        let onScreen = CGPoint(x: point.x + layout.picture.minX, y: point.y + layout.picture.minY)
        guard let place = MainLayout.unitPoint(onScreen, in: layout.picture) else { return }
        let camera = MainLayout.cameraPoint(place, turn: InterfaceSide.turn)
        if holds {
            model.screen.focus.hold(at: place, camera: camera)
        } else {
            model.screen.focus.tap(at: place, camera: camera)
        }
    }
}

/// Which way round the phone is held. The app has one window.
@MainActor enum InterfaceSide {
    static var turn: ScreenTurn {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return ScreenTurn(scene?.effectiveGeometry.interfaceOrientation ?? .landscapeRight)
    }
}

extension ScreenTurn {
    init(_ orientation: UIInterfaceOrientation) {
        self = switch orientation {
        case .portrait, .portraitUpsideDown: .upright
        case .landscapeLeft: .homeLeft
        default: .homeRight
        }
    }
}

private struct PictureTap: UIGestureRecognizerRepresentable {
    let action: (CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer { UITapGestureRecognizer() }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        if recognizer.state == .ended { action(context.converter.localLocation) }
    }
}

private struct PictureHold: UIGestureRecognizerRepresentable {
    /// The second value is false when the finger lifts.
    let action: (CGPoint, Bool) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer { UILongPressGestureRecognizer() }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began: action(context.converter.localLocation, true)
        case .ended, .cancelled, .failed: action(context.converter.localLocation, false)
        default: break
        }
    }
}

private struct FocusBox: View {
    let isLocked: Bool

    var body: some View {
        Rectangle()
            .strokeBorder(.yellow, lineWidth: isLocked ? 2.5 : 1.5)
            .frame(width: MainLayout.focusBoxSize, height: MainLayout.focusBoxSize)
            .overlay(alignment: .top) {
                if isLocked {
                    Text("Locked")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 6)
                        .background(.yellow, in: .capsule)
                        .offset(y: -9)
                }
            }
            .accessibilityLabel(isLocked ? "Focus locked" : "Focus")
    }
}

/// Up is brighter. One tenth of a stop per step, and a double tap goes back to 0.
private struct BrightnessSlider: View {
    static let range = -3.0...3.0

    let model: AppModel
    /// The value when the finger came down. nil = no finger.
    @State private var start: Double?
    @State private var sent = 0.0
    /// Goes back to false when the system cancels the drag, too.
    @GestureState private var isDragging = false

    private var bias: Double { start == nil ? model.camera.snapshot.exposure.biasEV : sent }

    var body: some View {
        GeometryReader { geometry in
            let travel = max(1, Double(geometry.size.height) - 36)
            let fraction = (Self.range.upperBound - bias) / (Self.range.upperBound - Self.range.lowerBound)
            ZStack(alignment: .top) {
                Capsule().fill(.yellow.opacity(0.7)).frame(width: 2)
                VStack(spacing: 0) {
                    Image(systemName: "sun.max.fill").font(.system(size: 18))
                    Text(bias.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false))))
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                }
                .frame(height: 36)
                .foregroundStyle(.yellow)
                .shadow(color: .black, radius: 2)
                .offset(y: min(max(fraction, 0), 1) * travel)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            .contentShape(Rectangle())
            .gesture(drag(travel: travel))
            .simultaneousGesture(TapGesture(count: 2).onEnded { set(0) })
        }
        .onChange(of: isDragging) { _, isDragging in
            model.screen.focus.isHeld = isDragging
            if !isDragging { start = nil }
        }
        .accessibilityElement()
        .accessibilityLabel("Brightness")
        .accessibilityValue("\(bias.formatted(.number.precision(.fractionLength(1)))) stops")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(bias + 0.3)
            case .decrement: set(bias - 0.3)
            @unknown default: break
            }
        }
    }

    private func drag(travel: Double) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if start == nil {
                    sent = model.camera.snapshot.exposure.biasEV
                    start = sent
                }
                let stops = -Double(value.translation.height) / travel * (Self.range.upperBound - Self.range.lowerBound)
                set((start ?? 0) + stops)
            }
            .updating($isDragging) { _, isDragging, _ in isDragging = true }
    }

    private func set(_ value: Double) {
        let limited = min(max(value, Self.range.lowerBound), Self.range.upperBound)
        let step = (limited * 10).rounded() / 10 + 0       // turns -0 into 0
        model.screen.focus.keepVisible()
        guard step != bias else { return }
        sent = step
        model.camera.setBias(step)
    }
}
