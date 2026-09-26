//
//  SpeechCoach.swift
//  Frameless — Guidance (B)
//
//  La voce dice DA CHE PARTE muovere il TELEFONO (la vibrazione da sola non può).
//  Parla poco: solo se lo stesso errore persiste, al massimo una frase ogni 1.5 s.
//

import Foundation
import AVFoundation
import UIKit
import Observation

// MARK: - Taratura voce (cambia qui)

enum SpeechTuning {
    /// Inverti se durante l'integrazione con la fotocamera le istruzioni risultano al contrario
    /// (la fotocamera frontale è specchiata).
    static let invertX = false
    static let invertY = false

    static let persistBeforeSpeaking = 1.5   // s: lo stesso errore dominante deve persistere
    static let minGapBetweenPhrases = 1.5    // s: al massimo una frase ogni…
    static let repeatSamePhraseAfter = 3.0   // s: ripete la stessa istruzione solo dopo…
    static let holdStillAfter = 0.3          // s allineato prima di dire "hold still" (una volta sola)
    static let rate = AVSpeechUtteranceDefaultSpeechRate
}

// MARK: - Coach

@Observable
final class SpeechCoach {
    /// Voce guida on/off (istruzioni automatiche e "done"). speak(_:) di A parla sempre.
    var isEnabled = true
    /// Step corrente: cambia le parole delle istruzioni (selfie vs documento sul tavolo).
    var mode: CaptureMode = .selfie {
        didSet { if mode != oldValue { resetGuidance() } }
    }
    /// Istruzione che la guida darebbe adesso (per la debug view).
    private(set) var currentInstruction = ""
    /// Ultima frase effettivamente pronunciata.
    private(set) var lastSpoken = ""

    private let synthesizer = AVSpeechSynthesizer()
    @ObservationIgnored private var candidate: Phrase?
    @ObservationIgnored private var candidateSince: TimeInterval = 0
    @ObservationIgnored private var lastSpokenPhrase: Phrase?
    @ObservationIgnored private var lastSpokenAt: TimeInterval = -Double.infinity
    @ObservationIgnored private var speakingImportant = false
    @ObservationIgnored private var audioSessionReady = false

    /// Chiamata da GuidanceEngine a ogni Position, con valori già filtrati e con zona morta (0 = allineato).
    func observe(dx: Double, dy: Double, distance: Double, ready: Bool, now: TimeInterval) {
        let phrase = Self.instruction(dx: dx, dy: dy, distance: distance, ready: ready)
        let text = phrase.text(for: mode)
        if currentInstruction != text { currentInstruction = text }
        if phrase != candidate {
            candidate = phrase
            candidateSince = now
        }
        guard isEnabled else { return }

        let persistence = phrase == .holdStill ? SpeechTuning.holdStillAfter : SpeechTuning.persistBeforeSpeaking
        guard now - candidateSince >= persistence else { return }
        guard now - lastSpokenAt >= SpeechTuning.minGapBetweenPhrases else { return }
        if phrase == lastSpokenPhrase {
            if phrase == .holdStill { return }   // "fermo" una volta sola finché resti allineato
            guard now - lastSpokenAt >= SpeechTuning.repeatSamePhraseAfter else { return }
        }
        if say(text, important: false) {
            lastSpokenPhrase = phrase
        }
    }

    /// Priorità: distanza → orizzontale → verticale. Le istruzioni dicono come muovere il TELEFONO.
    static func instruction(dx: Double, dy: Double, distance: Double, ready: Bool) -> Phrase {
        if ready { return .holdStill }
        let x = SpeechTuning.invertX ? -dx : dx
        let y = SpeechTuning.invertY ? -dy : dy
        if distance < 0 { return .closer }
        if distance > 0 { return .farther }
        if x < 0 { return .moveRight }
        if x > 0 { return .moveLeft }
        if y < 0 { return .moveUp }
        if y > 0 { return .moveDown }
        return .holdStill
    }

    /// Frase automatica importante (es. "done" dopo il lock-on): interrompe le istruzioni.
    func announce(_ phrase: Phrase) {
        resetGuidance()
        guard isEnabled else { return }
        if say(phrase.text(for: mode), important: true) {
            lastSpokenPhrase = phrase
        }
    }

    /// Niente più istruzioni. Interrompe solo una frase di guida, non "done" né un messaggio
    /// di speak(_:), così A può chiamare stop() subito dopo lockOn() senza tagliare "done".
    func stopGuidance() {
        resetGuidance()
        if synthesizer.isSpeaking && !speakingImportant {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    func resetGuidance() {
        candidate = nil
        lastSpokenPhrase = nil
        if !currentInstruction.isEmpty { currentInstruction = "" }
    }

    /// important = true interrompe ciò che si sta dicendo; false rinuncia se la voce è occupata.
    @discardableResult
    func say(_ text: String, important: Bool) -> Bool {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return false }

        if UIAccessibility.isVoiceOverRunning {
            // Con VoiceOver attivo parla VoiceOver: niente seconda voce sovrapposta.
            // Le istruzioni si mettono in coda dietro a ciò che VoiceOver sta dicendo.
            let announcement = NSAttributedString(string: message, attributes: [
                .accessibilitySpeechLanguage: Spoken.language,
                .accessibilitySpeechQueueAnnouncement: !important,
            ])
            UIAccessibility.post(notification: .announcement, argument: announcement)
        } else {
            if synthesizer.isSpeaking {
                guard important else { return false }
                synthesizer.stopSpeaking(at: .immediate)
            }
            activateAudioSessionIfNeeded()
            let utterance = AVSpeechUtterance(string: message)
            utterance.voice = AVSpeechSynthesisVoice(language: Spoken.language)
            utterance.rate = SpeechTuning.rate
            synthesizer.speak(utterance)
        }

        speakingImportant = important
        lastSpokenAt = ProcessInfo.processInfo.systemUptime
        lastSpoken = message
        return true
    }

    private func activateAudioSessionIfNeeded() {
        guard !audioSessionReady else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            // .playback: si sente anche con il tasto silenzioso attivo.
            try session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers])
            try session.setActive(true)
            audioSessionReady = true
        } catch {
            print("[Guidance] audio session non configurata: \(error)")
        }
    }
}
