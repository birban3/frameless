//
//  ContentView.swift
//  Frameless
//
//  Created by Giorgio on 26/09/26.
//

import SwiftUI

struct ContentView: View {
    /// Guidance used by the whole flow.
    /// Swap `LoggingGuidance()` with B's `GuidanceEngine()` once `guidance` is merged.
    @State private var guidance: any GuidanceOutput = LoggingGuidance()

    var body: some View {
        IdentityCheckView(guidance: guidance)
    }
}

#Preview {
    ContentView()
}
