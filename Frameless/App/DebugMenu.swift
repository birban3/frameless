import SwiftUI

/// Hidden developer menu, opened from the small "Debug" button.
struct DebugMenu: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(DebugSettings.overlayKey) private var showCaptureOverlay = true

    var body: some View {
        NavigationStack {
            List {
                Section("Capture") {
                    Toggle("Capture overlay", isOn: $showCaptureOverlay)
                }
                // Add NavigationLinks here: "Guidance debug" (B), "Baseline" (C).
            }
            .navigationTitle("Debug")
            .toolbar {
                Button("Done") { dismiss() }
            }
        }
    }
}

#Preview {
    DebugMenu()
}
