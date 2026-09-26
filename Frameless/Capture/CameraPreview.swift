import AVFoundation
import SwiftUI
import UIKit

/// Live camera preview. The front camera is mirrored (like a mirror),
/// which AVFoundation does by default on the preview layer.
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    /// Bumped by CaptureController after every camera (re)start: re-applies the portrait rotation
    /// to the preview connection, which is rebuilt when the camera switches.
    var refresh = 0

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        print("[Camera] preview layer created")   // once per check: a new one per step came up black
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
        uiView.setPortrait()
    }

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        override func layoutSubviews() {
            super.layoutSubviews()
            setPortrait()
        }

        /// Portrait, same rotation as the analysed frames.
        func setPortrait() {
            if let connection = previewLayer.connection, connection.isVideoRotationAngleSupported(90),
               connection.videoRotationAngle != 90 {
                connection.videoRotationAngle = 90
            }
        }
    }
}
