import SwiftUI

/// Root screen: intro → selfie → ID card (one side, then the other) → done.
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
        case .done: doneScreen
        // One branch for every capture step, so SwiftUI keeps the same screen (and camera preview layer):
        // a new preview layer per step came up black, with the camera still running behind it.
        case .selfie, .cardFirstSide, .cardSecondSide:
            CaptureScreen(mode: flow.state.captureMode ?? .selfie, title: captureTitle, capture: capture, onStartOver: startOver)
        }
    }

    /// Clears the photos and restarts the check from the selfie, from any step.
    private func startOver() {
        let wasSelfie = flow.state == .selfie
        flow.start()
        if wasSelfie { enter(.selfie) }   // state didn't change, so onChange won't restart the step
    }

    private func enter(_ state: FlowState) {
        if let mode = state.captureMode {
            capture.start(mode: mode, avoidSide: flow.sideToAvoid, guidance: guidance) { photo in
                flow.didCapture(photo)
            }
        } else {
            capture.stop()
            guidance.stop()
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
            Text(ScreenText.appName)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text(ScreenText.tagline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Spacer()
            Button(action: flow.start) {
                Text(ScreenText.start)
                    .font(.title.bold())
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityHint(ScreenText.startHint)
        }
        .padding()
    }

    private var captureTitle: String {
        switch flow.state {
        case .cardFirstSide: ScreenText.documentTitle
        case .cardSecondSide: ScreenText.cardSecondSideTitle
        default: ScreenText.selfieTitle
        }
    }

    private var doneScreen: some View {
        VStack(spacing: 24) {
            debugButton
            Text(ScreenText.allDone)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 12) {
                thumbnail(flow.selfie?.image, label: ScreenText.selfieTitle)
                thumbnail(flow.cardFirstSide?.displayImage, label: Self.cardLabel(flow.cardFirstSide?.cardSide))
                thumbnail(flow.cardSecondSide?.displayImage, label: Self.cardLabel(flow.cardSecondSide?.cardSide))
            }
            Spacer()
            Button(action: startOver) {
                Text(ScreenText.restart)
                    .font(.title.bold())
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityHint(ScreenText.restartHint)
        }
        .padding()
    }

    // MARK: - Pieces

    private var debugButton: some View {
        HStack {
            Spacer()
            Button(ScreenText.debug) { showDebugMenu = true }
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private static func cardLabel(_ side: CardSide?) -> String {
        switch side {
        case .front: ScreenText.cardFront
        case .back: ScreenText.cardBack
        case nil: ScreenText.cardUnknownSide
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
        .accessibilityLabel(ScreenText.photoLabel(label, missing: image == nil))
    }

}

#Preview {
    IdentityCheckView(guidance: LoggingGuidance())
}
