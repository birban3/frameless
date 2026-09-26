import SwiftUI

/// Root screen: intro → selfie → ID card (one side, then the other) → details (yes / no) → done.
struct IdentityCheckView: View {
    let guidance: any GuidanceOutput

    @State private var flow = FlowController()
    @State private var capture = CaptureController()
    @State private var confirm = ConfirmController()
    @State private var showDebugMenu = false

    var body: some View {
        content
            .sheet(isPresented: $showDebugMenu) { DebugMenu() }
            .onChange(of: flow.state, initial: true) { _, state in enter(state) }
    }

    @ViewBuilder private var content: some View {
        switch flow.state {
        case .intro: introScreen
        case .confirm: ConfirmScreen(confirm: confirm, onStartOver: startOver)
        case .done:
            ResultScreen(flow: flow, onReadAgain: readAgain, onStartOver: startOver, onDebug: { showDebugMenu = true })
        // One branch for every capture step, so SwiftUI keeps the same screen (and camera preview layer):
        // a new preview layer per step came up black, with the camera still running behind it.
        case .selfie, .cardFirstSide, .cardSecondSide, .rescanBack:
            CaptureScreen(mode: flow.state.captureMode ?? .selfie, title: captureTitle, capture: capture, onStartOver: startOver)
        }
    }

    /// Speech recognition and microphone permissions first (only the first time), then the selfie.
    private func begin() {
        confirm.requestPermissions { [flow] _ in flow.start() }
    }

    /// Clears everything and restarts the check from the selfie, from any step.
    private func startOver() {
        let wasSelfie = flow.state == .selfie
        flow.start()
        if wasSelfie { enter(.selfie) }   // state didn't change, so onChange won't restart the step
    }

    private func enter(_ state: FlowState) {
        if let mode = state.captureMode {
            capture.start(mode: mode, avoidSide: flow.sideToAvoid, turnOver: state == .cardSecondSide, guidance: guidance) { photo in
                flow.didCapture(photo)
            }
        } else {
            capture.stop()
            guidance.stop()
        }
        if state != .confirm { confirm.stop() }
        if let phrase = state.announcement {
            guidance.speak(phrase)
        }
        switch state {
        case .confirm: startConfirm()
        case .done: guidance.speak(Spoken.checkFinished(saved: flow.identity != nil))
        default: break
        }
    }

    private func startConfirm() {
        confirm.start(front: flow.cardFront?.displayImage, back: flow.cardBack?.displayImage, guidance: guidance) { outcome in
            switch outcome {
            case .confirmed(let data):
                let (selfie, front, back) = (flow.selfie?.image, flow.cardFront?.displayImage, flow.cardBack?.displayImage)
                Task { await IdentityStore.save(data, selfie: selfie, front: front, back: back) }
                flow.confirmed(data)
            case .rejected:
                flow.rejected()
            case .unreadable:
                guidance.speak(Spoken.couldNotRead)
                flow.unreadable()
            }
        }
    }

    /// "Read again": every detail, only when asked (they were already read before confirming).
    private func readAgain() {
        guidance.speak(Spoken.readAgain(flow.identity, expired: flow.identity?.isExpired() ?? false))
    }

    // MARK: - Screens

    private var introScreen: some View {
        VStack(spacing: 24) {
            HStack {
                Spacer()
                Button(ScreenText.debug) { showDebugMenu = true }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(ScreenText.appName)
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text(ScreenText.tagline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Spacer()
            Button(action: begin) {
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
        case .rescanBack: ScreenText.cardBackAgainTitle
        default: ScreenText.selfieTitle
        }
    }
}

#Preview {
    IdentityCheckView(guidance: LoggingGuidance())
}
