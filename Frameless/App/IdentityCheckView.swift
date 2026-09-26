import SwiftUI

/// Root screen: intro → selfie → document → done.
struct IdentityCheckView: View {
    let guidance: any GuidanceOutput

    @State private var flow = FlowController()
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

    private func enter(_ state: FlowState) {
        switch state {
        case .intro, .done: guidance.stop()
        case .selfie, .document: break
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

    // Placeholder until the camera lands (Milestone 2).
    private func captureScreen(_ mode: CaptureMode) -> some View {
        VStack(spacing: 24) {
            Text(mode == .selfie ? "Selfie" : "ID card")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text("Camera goes here.")
                .foregroundStyle(.secondary)
            Button("Capture now (debug)") {
                flow.didCapture(Self.placeholderImage(for: mode), mode: mode)
            }
            .buttonStyle(.bordered)
            Button("Cancel", action: flow.restart)
        }
        .padding()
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
            Button(action: flow.restart) {
                Text("Restart")
                    .font(.title.bold())
                    .frame(maxWidth: .infinity, minHeight: 120)
            }
            .buttonStyle(.borderedProminent)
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

    static func placeholderImage(for mode: CaptureMode) -> UIImage {
        let size = CGSize(width: 600, height: mode == .selfie ? 800 : 380)
        return UIGraphicsImageRenderer(size: size).image { context in
            UIColor.systemGray.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            (mode.rawValue.uppercased() as NSString).draw(
                at: CGPoint(x: 24, y: 24),
                withAttributes: [.font: UIFont.boldSystemFont(ofSize: 48), .foregroundColor: UIColor.white]
            )
        }
    }
}

#Preview {
    IdentityCheckView(guidance: LoggingGuidance())
}
