import SwiftUI
import UIKit

/// Full-screen camera for one capture step. The photo is taken automatically.
struct CaptureScreen: View {
    let mode: CaptureMode
    let capture: CaptureController
    /// Restarts the whole check from the selfie.
    let onStartOver: () -> Void

    @AppStorage(DebugSettings.overlayKey) private var showOverlay = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: capture.camera.session)
                .ignoresSafeArea()
                .accessibilityHidden(true)
            if showOverlay {
                CaptureDebugBox(capture: capture)
                    .ignoresSafeArea()
            }
            VStack(spacing: 12) {
                topBar
                Spacer()
                statusMessage
                if showOverlay {
                    CaptureDebugPanel(capture: capture)
                }
                Text(mode == .selfie ? "Selfie" : "ID card")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding()
        }
    }

    private var topBar: some View {
        HStack {
            Button("Start over", action: onStartOver)
                .buttonStyle(.bordered)
                .accessibilityHint("Restarts the identity check from the selfie.")
            Spacer()
            Button(showOverlay ? "Hide debug" : "Debug") { showOverlay.toggle() }
                .font(.footnote)
                .buttonStyle(.bordered)
        }
        .tint(.white)
    }

    @ViewBuilder private var statusMessage: some View {
        switch capture.status {
        case .denied:
            VStack(spacing: 8) {
                Text("Camera access is off.")
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .foregroundStyle(.white)
        case .unavailable:
            Text("No camera on this device.").foregroundStyle(.white)
        case .interrupted:
            Text("Camera paused.").foregroundStyle(.white)
        case .failed(let message):
            Text("Camera error: \(message)").foregroundStyle(.white)
        case .idle, .running:
            EmptyView()
        }
    }
}
