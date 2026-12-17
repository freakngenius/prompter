import AVFoundation
import SwiftUI
import UIKit

/// Full-screen live camera behind the script.
struct CameraPreview: UIViewRepresentable {
    let capture: CaptureEngine
    let mirrored: Bool
    /// Changes after each session reconfiguration, so the connection settings get re-applied.
    let configurationID: Int

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.previewLayer.session = capture.session
        view.previewLayer.videoGravity = .resizeAspectFill
        view.onShapeChange = { [weak capture] tall in capture?.previewShapeChanged(tall: tall) }
        capture.attachPreview(view.previewLayer)
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        view.apply(mirrored: mirrored)
        capture.refreshPreviewRotation()
    }
}

final class PreviewView: UIView {
    /// Tall (portrait) or wide (landscape), reported when the shape flips or the view lands in a window.
    var onShapeChange: ((Bool) -> Void)?
    private var reportedTall: Bool?

    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        // layerClass guarantees the type.
        layer as! AVCaptureVideoPreviewLayer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let tall = bounds.height >= bounds.width
        if tall != reportedTall {
            reportedTall = tall
            onShapeChange?(tall)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // The rotation coordinator only knows the preview angle once the layer is on screen.
        if window != nil, bounds.width > 0 { onShapeChange?(bounds.height >= bounds.width) }
    }

    func apply(mirrored: Bool) {
        guard let connection = previewLayer.connection, connection.isVideoMirroringSupported else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        connection.isVideoMirrored = mirrored
    }
}
