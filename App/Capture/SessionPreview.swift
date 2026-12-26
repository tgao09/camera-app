@preconcurrency import AVFoundation

/// Hands the session to a preview layer and to nobody else.
/// `@unchecked Sendable`: the session never changes, and AVFoundation allows a layer to connect to it on the main thread
/// while another queue configures it.
struct SessionPreview: CameraPreviewSource, @unchecked Sendable {
    let session: AVCaptureSession

    @MainActor func attach(to layer: AVCaptureVideoPreviewLayer) {
        // The engine cuts the layer's connection in layouts that don't use it. Setting the same session again
        // would do nothing, so it goes through nil to get a new one.
        if layer.session != nil { layer.session = nil }
        layer.session = session
        layer.videoGravity = .resizeAspect
        if let connection = layer.connection, connection.isVideoStabilizationSupported {
            connection.preferredVideoStabilizationMode = .off
        }
    }

    @MainActor func detach(from layer: AVCaptureVideoPreviewLayer) {
        layer.session = nil
    }
}
