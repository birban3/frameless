import SwiftUI
import UIKit

/// Full-screen camera for one capture step. The photo is taken automatically.
struct CaptureScreen: View {
    let mode: CaptureMode
    let title: String
    let capture: CaptureController
    /// Restarts the whole check from the selfie.
    let onStartOver: () -> Void

    @AppStorage(DebugSettings.overlayKey) private var showOverlay = true

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: capture.camera.session, refresh: capture.previewRefresh)
                .ignoresSafeArea()
                .accessibilityHidden(true)
            if capture.isSwitchingCamera {
                switchingCover
            }
            if showOverlay && !capture.isSwitchingCamera {
                CaptureDebugBox(capture: capture)
                    .ignoresSafeArea()
            }
            VStack(spacing: 12) {
                topBar
                Spacer()
                if capture.isWaitingForTurnOver {
                    // The voice says it; this is for whoever is watching.
                    Label(ScreenText.turnCardOver, systemImage: "arrow.triangle.2.circlepath")
                        .font(.title.bold())
                        .foregroundStyle(.white)
                        .padding()
                        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
                        .accessibilityHidden(true)
                }
                statusMessage
                if showOverlay {
                    CaptureDebugPanel(capture: capture)
                }
                Text(title)
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding()
        }
    }

    /// While the camera switches: the last frame, blurred, never a black screen.
    /// Hidden from VoiceOver: the voice says it if the switch is slow.
    private var switchingCover: some View {
        // Overlays, so the filled image never makes the screen wider than the display.
        Color.black
            .overlay {
                if let snapshot = capture.switchSnapshot {
                    Image(uiImage: snapshot)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .overlay {
                Text(ScreenText.switchingCamera)
                    .font(.title3.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(.black.opacity(0.4), in: Capsule())
            }
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }

    private var topBar: some View {
        HStack {
            Button(ScreenText.startOver, action: onStartOver)
                .buttonStyle(.bordered)
                .accessibilityHint(ScreenText.startOverHint)
            Spacer()
            Button(showOverlay ? ScreenText.hideDebug : ScreenText.debug) { showOverlay.toggle() }
                .font(.footnote)
                .buttonStyle(.bordered)
        }
        .tint(.white)
    }

    @ViewBuilder private var statusMessage: some View {
        switch capture.status {
        case .denied:
            VStack(spacing: 8) {
                Text(ScreenText.cameraOff)
                Button(ScreenText.openSettings) {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .buttonStyle(.borderedProminent)
            }
            .foregroundStyle(.white)
        case .unavailable:
            Text(ScreenText.noCamera).foregroundStyle(.white)
        case .interrupted:
            Text(ScreenText.cameraPaused).foregroundStyle(.white)
        case .failed(let message):
            Text(ScreenText.cameraError(message)).foregroundStyle(.white)
        case .idle, .running, .switching:
            EmptyView()
        }
    }
}
