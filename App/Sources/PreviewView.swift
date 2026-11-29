import SwiftUI
import AVFoundation

/// Vista previa de la cámara (capa de AVFoundation, sin copiar fotogramas).
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let landscape: Bool

    final class PreviewUIView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspect
        v.backgroundColor = .black
        return v
    }

    func updateUIView(_ v: PreviewUIView, context: Context) {
        if let c = v.previewLayer.connection, c.isVideoOrientationSupported {
            c.videoOrientation = landscape ? .landscapeRight : .portrait
        }
    }
}
