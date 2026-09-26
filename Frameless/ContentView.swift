//
//  ContentView.swift
//  Frameless
//
//  Created by Giorgio on 26/09/26.
//

import SwiftUI

struct ContentView: View {
    /// Guidance used by the whole flow. `LoggingGuidance()` logs instead, for testing without haptics.
    @State private var guidance: any GuidanceOutput = GuidanceEngine()

    var body: some View {
        IdentityCheckView(guidance: guidance)
    }
}

#Preview {
    ContentView()
}
