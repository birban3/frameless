//
//  SpeechCoach.swift
//  Frameless — Guidance
//
//  La voce dice DA CHE PARTE muovere il TELEFONO (la vibrazione da sola non può).
//  Parla poco: solo se lo stesso errore persiste, al massimo una frase ogni 1.5 s.
//  Priorità: le direzioni non interrompono mai suggerimenti, esiti, conferme o verdetti.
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
    /// Voce scelta: Zoe "ottimizzata" (Enhanced), poi Zoe Premium. Si scaricano in Impostazioni › Accessibilità ›
    /// Contenuto letto › Voci › Inglese. Se non ci sono: la migliore installata, poi quella di sistema.
    static let preferredVoices = ["com.apple.voice.enhanced.en-US.Zoe", "com.apple.voice.premium.en-US.Zoe"]
    static let preferredVoiceName = "Zoe"
    /// Con VoiceOver non sappiamo quando finisce di parlare: stima della durata di una frase.
    static let voiceOverSecondsPerCharacter = 0.07
}

/// Chi sta parlando decide chi può interrompere chi.
enum SpeechPriority: Int, Comparable {
    /// Istruzioni automatiche di direzione: si rinuncia se la voce è occupata.
    case direction
    /// Suggerimenti e frasi di stato della cattura: interrompono solo le direzioni.
    case hint
    /// Inizio passo, esiti, conferme, verdetti: mai interrotti; in coda tra loro.
    case important

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

// MARK: - Coach

@Observable
final class SpeechCoach {
    /// Voce guida on/off (istruzioni automatiche). speak(_:) parla sempre.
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
    /// Scelta una volta sola: la selezione della voce (AXCoreUtilities) chiamata da dentro un Task
    /// dà "unsafeForcedSync called from Swift Concurrent context" su iOS 26.
    @ObservationIgnored private let voice = SpeechCoach.bestVoice()
    /// Carica la voce all'avvio senza suonare nulla, così la prima frase non aspetta.
    @ObservationIgnored private let preloader = AVSpeechSynthesizer()
    @ObservationIgnored private let delegate = SynthesizerDelegate()
    /// Con VoiceOver: l'ultimo annuncio inviato, per sapere quando ha finito davvero.
    @ObservationIgnored private var lastAnnouncement = ""
    @ObservationIgnored private var announcementObserver: NSObjectProtocol?
    @ObservationIgnored private var candidate: Phrase?
    @ObservationIgnored private var candidateSince: TimeInterval = 0
    @ObservationIgnored private var lastSpokenPhrase: Phrase?
    @ObservationIgnored private var lastSpokenAt: TimeInterval = -Double.infinity
    /// Priorità più alta tra le frasi in coda nel sintetizzatore (vale solo mentre parla).
    @ObservationIgnored private var pendingPriority = SpeechPriority.direction
    /// Con VoiceOver: fino a quando stimiamo che la voce sia occupata, e con che priorità.
    @ObservationIgnored private var voiceOverBusyUntil: TimeInterval = 0
    @ObservationIgnored private var voiceOverPriority = SpeechPriority.direction
    /// Ultima volta che la voce ha iniziato o finito di parlare.
    @ObservationIgnored private var lastActivityAt: TimeInterval = -Double.infinity
    @ObservationIgnored private var audioSessionReady = false

    init() {
        synthesizer.delegate = delegate
        delegate.onDone = { [weak self] in self?.utteranceEnded() }
        Self.preload(voice, with: preloader)
        // VoiceOver dice quando ha finito un annuncio: niente stima, si ascolta subito dopo.
        announcementObserver = NotificationCenter.default.addObserver(
            forName: UIAccessibility.announcementDidFinishNotification, object: nil, queue: .main) { [weak self] note in
            let finished = note.userInfo?[UIAccessibility.announcementStringValueUserInfoKey] as? String
            MainActor.assumeIsolated { self?.announcementFinished(finished) }
        }
    }

    // MARK: - Voce

    /// Zoe (vedi `SpeechTuning.preferredVoices`), cercata per identificativo e poi per nome; altrimenti la migliore
    /// voce inglese installata (Premium > Enhanced), altrimenti quella di sistema. Tutto sul telefono: nessun ritardo.
    private static func bestVoice() -> AVSpeechSynthesisVoice? {
        let installed = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language == Spoken.language && !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.voiceTraits.contains(.isPersonalVoice)
        }
        let good = installed.filter { $0.quality != .default }
        print("[Voice] \(Spoken.language) enhanced/premium installed: "
              + (good.isEmpty ? "none" : good.map { "\($0.name) (\(label($0.quality)))" }.joined(separator: ", ")))
        let voice = SpeechTuning.preferredVoices.lazy.compactMap { AVSpeechSynthesisVoice(identifier: $0) }.first
            ?? good.filter { $0.name.hasPrefix(SpeechTuning.preferredVoiceName) }.min { $0.quality.rawValue < $1.quality.rawValue }
            ?? good.max { $0.quality.rawValue < $1.quality.rawValue }
            ?? AVSpeechSynthesisVoice(language: Spoken.language)
        print("[Voice] using \(voice?.name ?? "system") (\(voice.map { label($0.quality) } ?? "?"), \(voice?.identifier ?? "-"))")
        if UIAccessibility.isVoiceOverRunning {
            print("[Voice] VoiceOver is on: phrases are read by VoiceOver, with VoiceOver's own voice")
        }
        return voice
    }

    private static func label(_ quality: AVSpeechSynthesisVoiceQuality) -> String {
        switch quality {
        case .premium: "premium"
        case .enhanced: "enhanced"
        default: "default"
        }
    }

    /// Scrive una frase in un buffer (non si sente): la voce è già caricata quando serve.
    nonisolated private static func preload(_ voice: AVSpeechSynthesisVoice?, with synthesizer: AVSpeechSynthesizer) {
        let utterance = AVSpeechUtterance(string: "Ready.")
        utterance.voice = voice
        synthesizer.write(utterance) { _ in }
    }

    private func announcementFinished(_ text: String?) {
        guard UIAccessibility.isVoiceOverRunning, let text, text == lastAnnouncement else { return }
        let now = Self.now()
        voiceOverBusyUntil = min(voiceOverBusyUntil, now)
        lastActivityAt = now
    }

    /// Secondi da quando la voce ha smesso di parlare (0 mentre parla).
    var secondsSinceLastSpeech: TimeInterval {
        let now = Self.now()
        if isBusy(now: now) { return 0 }
        return max(0, now - max(lastActivityAt, voiceOverBusyUntil))
    }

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
        if say(text, priority: .direction, category: "direction.\(phrase)") {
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

    /// Niente più istruzioni. Interrompe solo una direzione, mai un suggerimento, un esito o un verdetto.
    func stopGuidance() {
        resetGuidance()
        if synthesizer.isSpeaking && pendingPriority == .direction {
            cancelAll()
        }
    }

    func resetGuidance() {
        candidate = nil
        lastSpokenPhrase = nil
        if !currentInstruction.isEmpty { currentInstruction = "" }
    }

    /// Dice `text` rispettando le priorità. false = rinunciato perché la voce è occupata da qualcosa di più importante.
    /// `category` va nel log `[Voice]` al posto del testo (mai dati personali).
    @discardableResult
    func say(_ text: String, priority: SpeechPriority, category: String) -> Bool {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return false }
        let now = Self.now()

        if UIAccessibility.isVoiceOverRunning {
            // Con VoiceOver attivo parla VoiceOver: niente seconda voce sovrapposta.
            let busy = now < voiceOverBusyUntil
            if busy && priority < .important && priority <= voiceOverPriority {
                Self.log("skipped", category, priority)
                return false
            }
            // Le frasi importanti si mettono in coda (mai tagliate); le altre interrompono solo direzioni.
            let queue = priority == .important || (busy && voiceOverPriority >= priority)
            let announcement = NSAttributedString(string: message, attributes: [
                .accessibilitySpeechLanguage: Spoken.language,
                .accessibilitySpeechQueueAnnouncement: queue,
            ])
            UIAccessibility.post(notification: .announcement, argument: announcement)
            lastAnnouncement = message
            let duration = Double(message.count) * SpeechTuning.voiceOverSecondsPerCharacter
            voiceOverBusyUntil = (queue && busy ? voiceOverBusyUntil : now) + duration
            voiceOverPriority = busy ? max(voiceOverPriority, priority) : priority
        } else {
            if synthesizer.isSpeaking {
                if priority == .important {
                    // Tra frasi importanti: in coda. Su qualcosa di meno importante: lo taglia.
                    if pendingPriority < .important { cancelAll() }
                } else if priority > pendingPriority {
                    cancelAll()
                } else {
                    Self.log("skipped", category, priority)
                    return false
                }
            } else {
                pendingPriority = .direction   // niente in coda: si riparte da zero
            }
            activateAudioSessionIfNeeded()
            let utterance = AVSpeechUtterance(string: message)
            utterance.voice = voice
            utterance.rate = SpeechTuning.rate
            pendingPriority = max(pendingPriority, priority)
            synthesizer.speak(utterance)
        }

        lastSpokenAt = now
        lastActivityAt = now
        lastSpoken = message
        Self.log("said", category, priority)
        return true
    }

    // MARK: - Stato della voce

    /// Occupata = il sintetizzatore sta parlando (o VoiceOver, stimato). Non dipende dal riconoscere
    /// le singole frasi nei callback: prima un confronto d'identità mancato la lasciava "occupata" per
    /// sempre e la regola dei 5 s di silenzio non scattava mai.
    private func isBusy(now: TimeInterval) -> Bool {
        synthesizer.isSpeaking || now < voiceOverBusyUntil
    }

    private func cancelAll() {
        pendingPriority = .direction
        synthesizer.stopSpeaking(at: .immediate)
    }

    private func utteranceEnded() {
        lastActivityAt = Self.now()
        if !synthesizer.isSpeaking { pendingPriority = .direction }
    }

    private static func log(_ what: String, _ category: String, _ priority: SpeechPriority) {
        // Directions are retried every frame while the voice is busy: logging each skip would flood the console.
        if what == "skipped" && priority == .direction { return }
        print("[Voice] \(what): \(category) (\(priority))")
    }

    private func activateAudioSessionIfNeeded() {
        guard !audioSessionReady else { return }
        do {
            try Self.useAudioSessionForSpeech()
            audioSessionReady = true
        } catch {
            print("[Guidance] audio session non configurata: \(error)")
        }
    }

    /// .playback: si sente anche con il tasto silenzioso attivo. AnswerListener la rimette così dopo aver ascoltato.
    nonisolated static func useAudioSessionForSpeech() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers])
        try session.setActive(true)
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
}

/// Riporta sul main thread (GCD, non un Task: vedi MainQueue) la fine o l'interruzione di ogni frase.
private nonisolated final class SynthesizerDelegate: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
    var onDone: (@MainActor () -> Void)?

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        ended()
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        ended()
    }

    private func ended() {
        let onDone = onDone
        MainQueue.async { onDone?() }
    }
}
