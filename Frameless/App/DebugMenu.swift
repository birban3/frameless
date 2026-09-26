import SwiftUI

/// Hidden developer menu, opened from the small "Debug" button.
struct DebugMenu: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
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
