//
//  HapticGuide.swift
//  Frameless — Guidance (B)
//
//  GuidanceEngine: Position → vibrazione (Core Haptics) + voce minima (SpeechCoach).
//  La vibrazione dice QUANTO sei vicino; la voce dice DA CHE PARTE andare.
//

import Foundation
import CoreHaptics
import Observation

// MARK: - Taratura (tutte le costanti da regolare sono qui)

enum GuidanceTuning {
    /// true  = più ti avvicini, più vibra forte e più gli impulsi accelerano (spec del team, stile Geiger).
    /// false = il contrario: vibra forte da lontano e si calma vicino al centro.
    static let strongerWhenClose = true

    // Filtro sui valori in ingresso
    static let alpha = 0.3                 // media mobile esponenziale (1 = nessun filtro, più basso = più liscio)
    static let deadZone = 0.1              // |valore| < deadZone → 0, cioè "allineato su quell'asse"

    // Vibrazione continua: valore = min + (max − min)·c
    static let intensityMin = 0.2
    static let intensityMax = 1.0
    static let sharpnessMin = 0.2
    static let sharpnessMax = 0.8

    // Impulsi "contatore Geiger": intervallo da lontano → da vicino
    static let pulseIntervalFar = 0.5      // secondi
    static let pulseIntervalNear = 0.08    // secondi
    static let pulseIntensityMin = 0.4
    static let pulseIntensityMax = 0.8     // < 1 così il lock-on (1.0) resta più forte
    static let pulseSharpness = 0.8

    // Lock-on: doppio colpo forte
    static let lockOnGap = 0.1             // secondi tra i due colpi
    static let lockOnCooldown = 1.5        // secondi in cui update() viene ignorato dopo lockOn()

    // Attesa (es. controllo della foto con Claude)
    static let waitTickIntensity = 0.35    // colpetto leggero: "sto lavorando"
    static let waitTickSharpness = 0.3

    // Sicurezza
    static let staleTimeout = 1.0          // secondi senza update() → silenzio (es. volto perso)
    static let tickInterval = 0.02         // secondi, risoluzione del timer degli impulsi

    // Messaggi al server haptics: AudioAnalytics scarta tutto oltre 32 al secondo ("rate-limit threshold").
    // Impulsi (max 12.5/s) + aggiornamenti della vibrazione continua (max 10/s) restano sotto.
    static let parameterMinInterval = 0.1  // secondi tra due aggiornamenti della vibrazione continua
    static let parameterMinChange = 0.03   // variazione minima di intensità o nitidezza per inviarla
    static let pulseLevels = 5             // intensità degli impulsi a livelli: un player riusato per livello
}

// MARK: - Step corrente

/// Quello che il flusso chiede alla guida oltre a GuidanceOutput (fuori da Contracts.swift):
/// parole diverse per selfie e documento, priorità delle frasi, da quanto tempo è in silenzio.
protocol FlowGuidance: AnyObject {
    var captureMode: CaptureMode { get set }
    /// Secondi da quando la voce ha smesso di parlare (0 mentre parla).
    var secondsSinceLastSpeech: TimeInterval { get }
    /// `category` finisce nel log `[Voice]` al posto del testo (mai dati personali).
    /// false = saltata perché la voce è occupata da qualcosa di più importante.
    @discardableResult
    func speak(_ text: String, priority: SpeechPriority, category: String) -> Bool
    /// Colpetto leggero durante un'attesa ("sto ancora lavorando").
    func waitingTick()
}

extension GuidanceEngine: FlowGuidance {
    var captureMode: CaptureMode {
        get { coach.mode }
        set { coach.mode = newValue }
    }

    var secondsSinceLastSpeech: TimeInterval { coach.secondsSinceLastSpeech }

    @discardableResult
    func speak(_ text: String, priority: SpeechPriority, category: String) -> Bool {
        coach.say(text, priority: priority, category: category)
    }

    func waitingTick() {
        playTransient(.waitTick)
    }
}

// MARK: - Motore

/// Uso da App (A), tutto sul MainActor (isolamento di default del progetto):
///
///     let guide = GuidanceEngine()
///     guide.update(position)        // ~15 volte al secondo; la prima chiamata avvia la vibrazione
///     guide.lockOn()                // aggancio: doppio colpo forte + "done"
///     guide.speak(verdict.action)   // legge il giudizio di Claude
///     guide.stop()                  // ferma tutto; un update() successivo riparte
@Observable
final class GuidanceEngine: GuidanceOutput {

    // Stato leggibile (lo mostra GuidanceDebugView)
    let hapticsSupported: Bool
    let coach = SpeechCoach()

    private(set) var isRunning = false
    private(set) var isLocked = false
    private(set) var isStale = false
    private(set) var filteredDx = 0.0
    private(set) var filteredDy = 0.0
    private(set) var filteredDistance = 0.0
    private(set) var errorAmount = 1.0     // e = max(|dx|, |dy|, |distance|) in [0, 1]
    private(set) var closeness = 0.0       // c = 1 − e
    private(set) var intensity = 0.0
    private(set) var sharpness = 0.0
    private(set) var pulseInterval = 0.5

    @ObservationIgnored private var engine: CHHapticEngine?
    @ObservationIgnored private var engineNeedsStart = true
    @ObservationIgnored private var continuousPlayer: (any CHHapticAdvancedPatternPlayer)?
    /// Un player per colpo, creato una volta e riusato (un player nuovo a ogni impulso superava il limite di messaggi).
    @ObservationIgnored private var transientPlayers: [Transient: any CHHapticPatternPlayer] = [:]
    @ObservationIgnored private var lastSentLevel = -1.0
    @ObservationIgnored private var lastSentSharpness = -1.0
    @ObservationIgnored private var lastSentAt: TimeInterval = 0
    /// Timer GCD, non un Task: da dentro un Task Core Haptics e la voce danno "unsafeForcedSync" (vedi MainQueue).
    @ObservationIgnored private let ticker = MainTicker()
    @ObservationIgnored private var hasFilterState = false
    @ObservationIgnored private var emaDx = 0.0
    @ObservationIgnored private var emaDy = 0.0
    @ObservationIgnored private var emaDistance = 0.0
    @ObservationIgnored private var drive = 0.0
    @ObservationIgnored private var lastUpdateAt: TimeInterval = 0
    @ObservationIgnored private var lastPulseAt: TimeInterval = 0
    @ObservationIgnored private var lockedAt: TimeInterval = 0

    /// L'evento continuo dura al massimo 30 s: lo mandiamo in loop.
    private static let continuousDuration: TimeInterval = 30
    /// Nitidezza di base dell'evento continuo; hapticSharpnessControl si somma a questa.
    private static let baseSharpness: Float = 0.5

    init() {
        hapticsSupported = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    }

    // MARK: GuidanceOutput

    func update(_ position: Position) {
        let now = Self.now()
        if isLocked {
            guard now - lockedAt >= GuidanceTuning.lockOnCooldown else { return }
            isLocked = false
        }
        lastUpdateAt = now

        // 1. Filtro: media mobile esponenziale (niente tremolio)
        let rawDx = Self.clamp(position.dx)
        let rawDy = Self.clamp(position.dy)
        let rawDistance = Self.clamp(position.distance)
        if hasFilterState {
            let a = GuidanceTuning.alpha
            emaDx += a * (rawDx - emaDx)
            emaDy += a * (rawDy - emaDy)
            emaDistance += a * (rawDistance - emaDistance)
        } else {
            emaDx = rawDx
            emaDy = rawDy
            emaDistance = rawDistance
            hasFilterState = true
        }

        // 2. Zona morta attorno allo zero
        filteredDx = Self.deadZoned(emaDx)
        filteredDy = Self.deadZoned(emaDy)
        filteredDistance = Self.deadZoned(emaDistance)

        // 3. Errore complessivo e vicinanza
        errorAmount = min(1, max(abs(filteredDx), abs(filteredDy), abs(filteredDistance)))
        closeness = 1 - errorAmount

        // 4. Vibrazione = QUANTO sei vicino
        drive = GuidanceTuning.strongerWhenClose ? closeness : errorAmount
        intensity = Self.lerp(GuidanceTuning.intensityMin, GuidanceTuning.intensityMax, drive)
        sharpness = Self.lerp(GuidanceTuning.sharpnessMin, GuidanceTuning.sharpnessMax, drive)
        pulseInterval = Self.lerp(GuidanceTuning.pulseIntervalFar, GuidanceTuning.pulseIntervalNear, drive)
        if isStale { isStale = false }

        if !isRunning {
            start()
        } else if continuousPlayer == nil {
            startContinuous()   // es. dopo un reset del motore o un ritorno in primo piano
        } else {
            sendContinuousParameters()
        }

        // 5. Voce = DA CHE PARTE andare
        coach.observe(dx: filteredDx, dy: filteredDy, distance: filteredDistance,
                      ready: position.ready, now: now)
    }

    func lockOn() {
        haltOutput()
        isRunning = false
        isStale = false
        isLocked = true
        lockedAt = Self.now()
        playTransient(.lockOn)
        // Solo vibrazione: l'esito ("Photo accepted.", poi il controllo) lo dice il flusso.
        coach.stopGuidance()
    }

    /// Esiti, verdetti, inizio passo: priorità massima, mai interrotti.
    func speak(_ text: String) {
        coach.say(text, priority: .important, category: "flow")
    }

    func stop() {
        haltOutput()
        isRunning = false
        isLocked = false
        isStale = false
        hasFilterState = false
        coach.stopGuidance()
    }

    // MARK: Extra (fuori dal protocollo)

    /// Avvia la vibrazione senza aspettare il primo update() (update() lo fa da solo).
    func start() {
        guard !isRunning else { return }
        isRunning = true
        isLocked = false
        isStale = false
        lastUpdateAt = Self.now()
        lastPulseAt = 0
        startContinuous()
        startTicking()
    }

    // MARK: Impulsi Geiger

    private func startTicking() {
        ticker.start(every: GuidanceTuning.tickInterval) { [weak self] in self?.tick() }
    }

    private func tick() {
        guard isRunning else { return }
        let now = Self.now()

        // Nessun dato da un po' (es. volto perso): silenzio finché non torna un update().
        if now - lastUpdateAt > GuidanceTuning.staleTimeout {
            if !isStale {
                isStale = true
                sendContinuousParameters(force: true)
            }
            return
        }

        guard now - lastPulseAt >= pulseInterval else { return }
        lastPulseAt = now
        let top = Double(GuidanceTuning.pulseLevels - 1)
        playTransient(.pulse(level: Int((drive * top).rounded())))
    }

    private func haltOutput() {
        ticker.stop()
        if let player = continuousPlayer {
            try? player.stop(atTime: CHHapticTimeImmediate)
        }
        continuousPlayer = nil
    }

    // MARK: Core Haptics

    /// Crea e avvia il CHHapticEngine se serve. false se non disponibile (es. simulatore).
    private func ensureEngine() -> Bool {
        guard hapticsSupported else { return false }
        if engine == nil {
            do {
                let newEngine = try CHHapticEngine()
                newEngine.playsHapticsOnly = true
                newEngine.isAutoShutdownEnabled = false
                // Gli handler arrivano su una coda interna: torniamo sul MainActor.
                newEngine.resetHandler = { @Sendable [weak self] in
                    guard let self else { return }
                    MainQueue.async { self.engineDidReset() }
                }
                newEngine.stoppedHandler = { @Sendable [weak self] reason in
                    guard let self else { return }
                    MainQueue.async { self.engineDidStop(reason) }
                }
                engine = newEngine
                engineNeedsStart = true
            } catch {
                print("[Guidance] CHHapticEngine non creato: \(error)")
                return false
            }
        }
        if engineNeedsStart {
            do {
                try engine?.start()
                engineNeedsStart = false
            } catch {
                print("[Guidance] avvio motore haptics fallito: \(error)")
                return false
            }
        }
        return true
    }

    private func engineDidReset() {
        // Il server haptics è stato resettato: i player vecchi non valgono più.
        continuousPlayer = nil
        transientPlayers.removeAll()
        engineNeedsStart = true
        if isRunning { startContinuous() }
    }

    private func engineDidStop(_ reason: CHHapticEngine.StoppedReason) {
        print("[Guidance] motore haptics fermato, motivo \(reason.rawValue)")
        continuousPlayer = nil
        transientPlayers.removeAll()
        engineNeedsStart = true
        // Riprova subito; se fallisce (app in background) riprova al prossimo update().
        if isRunning { startContinuous() }
    }

    /// Evento continuo lungo in loop, modulato poi con hapticIntensityControl / hapticSharpnessControl.
    private func startContinuous() {
        guard ensureEngine(), let engine else { return }
        do {
            let event = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: Self.baseSharpness),
                ],
                relativeTime: 0,
                duration: Self.continuousDuration)
            let pattern = try CHHapticPattern(events: [event], parameters: currentControls())
            let player = try engine.makeAdvancedPlayer(with: pattern)
            player.loopEnabled = true
            try player.start(atTime: CHHapticTimeImmediate)
            continuousPlayer = player
            markParametersSent()
        } catch {
            print("[Guidance] vibrazione continua non avviata: \(error)")
        }
    }

    /// Al massimo 10 volte al secondo, e solo se il valore è cambiato davvero (non a ogni frame).
    /// `force`: il passaggio a silenzio (dati vecchi) parte sempre.
    private func sendContinuousParameters(force: Bool = false) {
        guard let player = continuousPlayer else { return }
        if !force {
            let changed = abs(currentLevel - lastSentLevel) >= GuidanceTuning.parameterMinChange
                || abs(sharpness - lastSentSharpness) >= GuidanceTuning.parameterMinChange
            guard changed, Self.now() - lastSentAt >= GuidanceTuning.parameterMinInterval else { return }
        }
        try? player.sendParameters(currentControls(), atTime: CHHapticTimeImmediate)
        markParametersSent()
    }

    private var currentLevel: Double { isStale ? 0 : intensity }

    private func markParametersSent() {
        lastSentLevel = currentLevel
        lastSentSharpness = sharpness
        lastSentAt = Self.now()
    }

    private func currentControls() -> [CHHapticDynamicParameter] {
        let level = currentLevel
        return [
            // intensityControl moltiplica l'intensità dell'evento (che è 1)
            CHHapticDynamicParameter(parameterID: .hapticIntensityControl,
                                     value: Float(level), relativeTime: 0),
            // sharpnessControl si somma alla nitidezza dell'evento (baseSharpness)
            CHHapticDynamicParameter(parameterID: .hapticSharpnessControl,
                                     value: Float(sharpness) - Self.baseSharpness, relativeTime: 0),
        ]
    }

    /// I colpi della guida. Ognuno ha il suo player, creato la prima volta e poi riavviato.
    enum Transient: Hashable {
        case lockOn, waitTick
        /// 0…pulseLevels-1, dal più debole al più forte.
        case pulse(level: Int)

        var taps: [(time: TimeInterval, intensity: Double, sharpness: Double)] {
            switch self {
            case .lockOn:
                [(0, 1, 1), (GuidanceTuning.lockOnGap, 1, 1)]
            case .waitTick:
                [(0, GuidanceTuning.waitTickIntensity, GuidanceTuning.waitTickSharpness)]
            case .pulse(let level):
                [(0, GuidanceEngine.lerp(GuidanceTuning.pulseIntensityMin, GuidanceTuning.pulseIntensityMax,
                                         Double(level) / Double(GuidanceTuning.pulseLevels - 1)),
                  GuidanceTuning.pulseSharpness)]
            }
        }
    }

    private func playTransient(_ transient: Transient) {
        guard ensureEngine(), let engine else { return }
        do {
            let player: any CHHapticPatternPlayer
            if let reused = transientPlayers[transient] {
                player = reused
            } else {
                let events = transient.taps.map { tap in
                    CHHapticEvent(
                        eventType: .hapticTransient,
                        parameters: [
                            CHHapticEventParameter(parameterID: .hapticIntensity, value: Float(tap.intensity)),
                            CHHapticEventParameter(parameterID: .hapticSharpness, value: Float(tap.sharpness)),
                        ],
                        relativeTime: tap.time)
                }
                player = try engine.makePlayer(with: CHHapticPattern(events: events, parameters: []))
                transientPlayers[transient] = player
            }
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            transientPlayers[transient] = nil
            print("[Guidance] impulso non riprodotto: \(error)")
        }
    }

    // MARK: Utilità

    private static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    private static func clamp(_ value: Double) -> Double {
        value.isFinite ? min(1, max(-1, value)) : 0
    }

    private static func deadZoned(_ value: Double) -> Double {
        abs(value) < GuidanceTuning.deadZone ? 0 : value
    }

    fileprivate static func lerp(_ from: Double, _ to: Double, _ t: Double) -> Double {
        from + (to - from) * t
    }
}
