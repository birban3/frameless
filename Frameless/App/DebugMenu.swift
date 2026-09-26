import SwiftUI

/// Hidden developer menu, opened from the small "Debug" button.
struct DebugMenu: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(DebugSettings.overlayKey) private var showCaptureOverlay = true

    var body: some View {
        NavigationStack {
            List {
                Section(ScreenText.captureSection) {
                    Toggle(ScreenText.captureOverlay, isOn: $showCaptureOverlay)
                }
                Section(ScreenText.guidanceSection) {
                    NavigationLink(ScreenText.guidanceDebug) { GuidanceDebugView() }
                }
                // Add NavigationLink here: "Baseline" (C).
            }
            .navigationTitle(ScreenText.debug)
            .toolbar {
                Button(ScreenText.close) { dismiss() }
            }
        }
    }
}

#Preview {
    DebugMenu()
}
