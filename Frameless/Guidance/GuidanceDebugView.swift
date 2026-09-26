//
//  GuidanceDebugView.swift
//  Frameless — Guidance (B)
//
//  Schermata di prova del motore di guida, senza fotocamera.
//  Tre slider (dx, dy, distanza) al posto di Capture; si usa anche con VoiceOver e schermo spento.
//

import Foundation
import SwiftUI
import UIKit
import Observation

// MARK: - Modello: slider + "finta fotocamera" che invia Position a ~15 fps

@Observable
final class GuidanceDebugModel {
    let engine = GuidanceEngine()

    var dx = 0.8
    var dy = -0.6
    var distance = -0.9
    var ready = false
    private(set) var isFeeding = false
    private(set) var isSimulating = false

    @ObservationIgnored private var feedTask: Task<Void, Never>?
    @ObservationIgnored private var simulationTask: Task<Void, Never>?

    static let feedRate = 15.0             // Hz, come la fotocamera di A
    static let simulationDuration = 6.0    // s da errore grande a zero
    static let holdBeforeLock = 0.5        // s allineati prima del lock-on, come l'auto-scatto di A

    var position: Position {
        Position(dx: dx, dy: dy, distance: distance, ready: ready)
    }

    var voiceOn: Bool {
        get { engine.coach.isEnabled }
        set { engine.coach.isEnabled = newValue }
    }

    /// Ogni cambio di slider/toggle invia subito la nuova Position (e avvia se era fermo).
    func inputChanged() {
        if isFeeding {
            engine.update(position)
        } else {
            start()
        }
    }

    func start() {
        engine.start()
        engine.update(position)
        startFeed()
    }

    func stop() {
        cancelSimulation()
        stopFeed()
        engine.stop()
    }

    func lockOn() {
        cancelSimulation()
        stopFeed()
        engine.lockOn()
    }

    func testVoice() {
        engine.speak(Phrase.allCases.map { $0.text(for: engine.coach.mode) }.joined(separator: ", "))
    }

    /// Porta da solo i valori da errore grande a zero, tiene fermo 0.5 s e fa lockOn.
    func simulateApproach() {
        cancelSimulation()
        let startsFar = max(abs(dx), abs(dy), abs(distance)) >= 0.5
        let from = startsFar ? (dx: dx, dy: dy, distance: distance) : (dx: 0.8, dy: -0.6, distance: -0.9)
        dx = from.dx
        dy = from.dy
        distance = from.distance
        ready = false
        if !isFeeding { start() }
        isSimulating = true

        let duration = GuidanceDebugModel.simulationDuration
        let hold = GuidanceDebugModel.holdBeforeLock
        simulationTask = Task { [weak self] in
            let fps = 30.0
            let steps = Int(duration * fps)
            let frameNanos = UInt64(1_000_000_000 / fps)
            for step in 0...steps {
                guard !Task.isCancelled, let model = self else { return }
                let k = 1 - Double(step) / Double(steps)   // 1 → 0
                model.dx = from.dx * k
                model.dy = from.dy * k
                model.distance = from.distance * k
                try? await Task.sleep(nanoseconds: frameNanos)
            }
            guard !Task.isCancelled, let model = self else { return }
            model.ready = true
            try? await Task.sleep(nanoseconds: UInt64(hold * 1_000_000_000))
            guard !Task.isCancelled, let model = self else { return }
            model.lockOn()
        }
    }

    private func startFeed() {
        guard !isFeeding else { return }
        isFeeding = true
        let nanos = UInt64(1_000_000_000 / GuidanceDebugModel.feedRate)
        feedTask = Task { [weak self] in
            while !Task.isCancelled, let model = self {
                model.engine.update(model.position)
                try? await Task.sleep(nanoseconds: nanos)
            }
        }
    }

    private func stopFeed() {
        feedTask?.cancel()
        feedTask = nil
        isFeeding = false
    }

    private func cancelSimulation() {
        simulationTask?.cancel()
        simulationTask = nil
        isSimulating = false
    }
}

// MARK: - Vista

struct GuidanceDebugView: View {
    @State private var model = GuidanceDebugModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                readout
                axisSlider(ScreenText.sliderX, value: $model.dx)
                axisSlider(ScreenText.sliderY, value: $model.dy)
                axisSlider(ScreenText.sliderDistance, value: $model.distance)
                Toggle(ScreenText.readyToggle, isOn: Binding(
                    get: { model.ready },
                    set: { newValue in
                        model.ready = newValue
                        model.inputChanged()
                    }))
                Toggle(ScreenText.voiceToggle, isOn: $model.voiceOn)
                buttons
            }
            .padding()
        }
        .navigationTitle(ScreenText.guidanceTitle)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear {
            model.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    // Valori calcolati, in grande
    private var readout: some View {
        let engine = model.engine
        let instruction = engine.coach.currentInstruction.isEmpty ? "—" : engine.coach.currentInstruction
        let spoken = engine.coach.lastSpoken.isEmpty ? "—" : engine.coach.lastSpoken
        return VStack(alignment: .leading, spacing: 4) {
            Text(status).font(.headline)
            Text("e \(fmt(engine.errorAmount))   c \(fmt(engine.closeness))")
            Text("\(ScreenText.intensity) \(fmt(engine.intensity))")
            Text("\(ScreenText.sharpness) \(fmt(engine.sharpness))")
            Text("\(ScreenText.pulseEvery) \(Int(engine.pulseInterval * 1000)) ms")
            Text("\(ScreenText.instruction): \(instruction)")
            Text("\(ScreenText.spoken): \(spoken)").font(.body)
        }
        .font(.system(.title2, design: .monospaced))
        .accessibilityElement(children: .combine)
    }

    private var status: String {
        let engine = model.engine
        var parts: [String] = []
        if engine.isLocked {
            parts.append(ScreenText.locked)
        } else if engine.isStale {
            parts.append(ScreenText.paused)
        } else {
            parts.append(engine.isRunning ? ScreenText.running : ScreenText.stopped)
        }
        if model.isSimulating { parts.append(ScreenText.simulating) }
        if !engine.hapticsSupported { parts.append(ScreenText.noHaptics) }
        return parts.joined(separator: " · ")
    }

    private func axisSlider(_ title: String, value: Binding<Double>) -> some View {
        let binding = Binding<Double>(
            get: { value.wrappedValue },
            set: { newValue in
                value.wrappedValue = newValue
                model.inputChanged()
            })
        return VStack(alignment: .leading, spacing: 4) {
            Text("\(title): \(fmt(value.wrappedValue))")
            Slider(value: binding, in: -1...1)
                .accessibilityLabel(title)
                .accessibilityValue(fmt(value.wrappedValue))
        }
    }

    private var buttons: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                bigButton(ScreenText.startButton, systemImage: "play.fill") { model.start() }
                bigButton(ScreenText.stopButton, systemImage: "stop.fill") { model.stop() }
            }
            HStack(spacing: 12) {
                bigButton(ScreenText.lockOnButton, systemImage: "scope") { model.lockOn() }
                bigButton(ScreenText.testVoiceButton, systemImage: "speaker.wave.2.fill") { model.testVoice() }
            }
            bigButton(ScreenText.simulateButton, systemImage: "wand.and.stars") { model.simulateApproach() }
                .accessibilityHint(ScreenText.simulateHint)
        }
    }

    private func bigButton(_ title: String, systemImage: String,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
    }

    private func fmt(_ value: Double) -> String {
        String(format: "%.2f", value)
    }
}

#Preview {
    NavigationStack {
        GuidanceDebugView()
    }
}
