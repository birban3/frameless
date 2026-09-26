import SwiftUI

/// Root screen: intro → selfie → document → done.
struct IdentityCheckView: View {
    let guidance: any GuidanceOutput

    @State private var flow = FlowController()
    @State private var capture = CaptureController()
    @State private var showDebugMenu = false

    var body: some View {
        content
            .sheet(isPresented: $showDebugMenu) { DebugMenu() }
            .onChange(of: flow.state, initial: true) { _, state in enter(state) }
    }

    @ViewBuilder private var content: some View {
        switch flow.state {
        case .intro: introScreen
        case .selfie: captureScreen(.selfie)
        case .document: captureScreen(.document)
        case .done: doneScreen
        }
    }

    /// Clears the photos and restarts the check from the selfie, from any step.
    private func startOver() {
        let wasSelfie = flow.state == .selfie
        flow.start()
        if wasSelfie { enter(.selfie) }   // state didn't change, so onChange won't restart the step
    }

    private func enter(_ state: FlowState) {
        switch state {
        case .intro, .done:
            capture.stop()
            guidance.stop()
        case .selfie, .document:
            let mode: CaptureMode = state == .selfie ? .selfie : .document
            capture.start(mode: mode, guidance: guidance) { image, mode in
                flow.didCapture(image, mode: mode)
            }
        }
        if let phrase = state.announcement {
            guidance.speak(phrase)
        }
    }

    // MARK: - Screens

    private var introScreen: some View {
        VStack(spacing: 24) {
            debugButton
            Spacer()
            Text("Frameless")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text("Selfie and ID photo, guided by vibration and voice.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Spacer()
            Button(action: flow.start) {
                Text("Start identity check")
                    .font(.title.bold())
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityHint("Takes a selfie, then a photo of your ID card.")
        }
        .padding()
    }

    private func captureScreen(_ mode: CaptureMode) -> some View {
        CaptureScreen(mode: mode, capture: capture, onStartOver: startOver)
    }

    private var doneScreen: some View {
        VStack(spacing: 24) {
            debugButton
            Text("All done")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 16) {
                thumbnail(flow.selfieImage, label: "Selfie")
                thumbnail(flow.documentImage, label: "ID card")
            }
            Spacer()
            Button(action: startOver) {
                Text("Restart")
                    .font(.title.bold())
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityHint("Starts the identity check again from the selfie.")
        }
        .padding()
    }

    // MARK: - Pieces

    private var debugButton: some View {
        HStack {
            Spacer()
            Button("Debug") { showDebugMenu = true }
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private func thumbnail(_ image: UIImage?, label: String) -> some View {
        VStack {
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: 240)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            Text(label).font(.caption)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(image == nil ? "\(label) photo missing" : "\(label) photo")
    }

}

#Preview {
    IdentityCheckView(guidance: LoggingGuidance())
}
