import Observation
import UIKit

nonisolated enum ConfirmTuning {
    /// How long to listen for "yes" or "no" each time.
    static let listenSeconds: Double = 6
    /// While reading: a tick this often, and "Still reading." once after this long.
    static let waitTickInterval: Double = 1.5
    static let stillReadingAfter: Double = 5
    /// Listening starts once the voice has been quiet this long (it must not hear itself). Kept short:
    /// people answer as soon as the question ends, and a "yes" said before listening starts is lost.
    static let quietBeforeListening: Double = 0.15
    static let voiceCheckInterval: Double = 0.1
    /// Listening that fails this many times (microphone busy, recognizer unavailable) → buttons only.
    static let maxListenFailures = 2
    /// VoiceOver focus changes in the first moment of listening come from the screen updating, not from the person.
    static let ignoreFocusChangesFor: Double = 1
    /// Without voice recognition: remind how to answer after this long.
    static let tapReminderAfter: Double = 8
}

/// Step 3: reads the details from the card, says them, and waits for "yes" or "no"
/// (by voice, recognised on the phone, or with the buttons).
///
/// With VoiceOver, moving the focus stops the listening: VoiceOver reading "Yes, button" must not count as an answer.
@Observable
final class ConfirmController {
    enum Phase { case idle, reading, asking, listening, waitingForTap }
    enum Outcome { case confirmed(IdentityData), rejected, unreadable }

    private(set) var phase: Phase = .idle
    private(set) var data: IdentityData?
    private(set) var isExpired = false

    @ObservationIgnored private let listener = AnswerListener()
    @ObservationIgnored private let checker = QualityChecker()
    @ObservationIgnored private var guidance: (any GuidanceOutput)?
    @ObservationIgnored private var onOutcome: ((Outcome) -> Void)?
    /// Bumped on every start/stop: late results and timers from an earlier run are dropped.
    @ObservationIgnored private var generation = 0
    // GCD timers, not Tasks: they speak and vibrate (see MainQueue).
    @ObservationIgnored private let readingTicker = MainTicker()
    @ObservationIgnored private let voiceWatcher = MainTicker()
    @ObservationIgnored private var readStartedAt: TimeInterval = 0
    @ObservationIgnored private var saidStillReading = false
    @ObservationIgnored private var noAnswers = 0
    @ObservationIgnored private var askedAt: TimeInterval = 0
    /// Listening that couldn't start; at `maxListenFailures`, buttons only for this run.
    @ObservationIgnored private var listenFailures = 0
    @ObservationIgnored private var listeningStartedAt: TimeInterval = 0
    @ObservationIgnored private var focusObserver: NSObjectProtocol?

    init() {
        focusObserver = NotificationCenter.default.addObserver(
            forName: UIAccessibility.elementFocusedNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.voiceOverFocusMoved() }
        }
    }

    /// Speech recognition and microphone permissions (system alerts the first time), asked before the check starts.
    func requestPermissions(_ done: @escaping @MainActor @Sendable (Bool) -> Void) {
        listener.requestPermissions(done)
    }

    func start(front: UIImage?, back: UIImage?, guidance: any GuidanceOutput, onOutcome: @escaping (Outcome) -> Void) {
        stop()
        let generation = generation
        self.guidance = guidance
        self.onOutcome = onOutcome
        phase = .reading
        readStartedAt = Self.now()
        readingTicker.start(every: ConfirmTuning.waitTickInterval) { [weak self] in self?.readingTick() }
        // The Task is only for the await: the result comes back through GCD (see MainQueue).
        Task { [weak self, checker] in
            let data = await IdentityReader.read(front: front, back: back, checker: checker)
            guard let self else { return }
            MainQueue.async { self.didRead(data, generation: generation) }
        }
    }

    func stop() {
        generation += 1
        readingTicker.stop()
        voiceWatcher.stop()
        listener.cancel()
        phase = .idle
        data = nil
        isExpired = false
        noAnswers = 0
        saidStillReading = false
        listenFailures = 0
        onOutcome = nil
    }

    /// The Yes / No buttons.
    func answer(_ answer: Answer) {
        guard data != nil, phase != .idle, phase != .reading else { return }
        listener.cancel()
        voiceWatcher.stop()
        respond(to: answer)
    }

    // MARK: - Steps

    private func readingTick() {
        (guidance as? FlowGuidance)?.waitingTick()
        if !saidStillReading, Self.now() - readStartedAt >= ConfirmTuning.stillReadingAfter {
            saidStillReading = true
            say(Spoken.stillReading, "confirm.stillReading")
        }
    }

    private func didRead(_ data: IdentityData?, generation: Int) {
        guard generation == self.generation else { return }
        readingTicker.stop()
        guard let data else { return finish(.unreadable) }
        self.data = data
        isExpired = data.isExpired()
        ask(Spoken.confirmQuestion(data, expired: isExpired, canListen: canListen))
    }

    private var canListen: Bool { listenFailures < ConfirmTuning.maxListenFailures && listener.canListen }

    /// Says `text`, then listens (or waits for a tap) once the voice is quiet.
    private func ask(_ text: String) {
        phase = .asking
        say(text, "confirm.ask")
        askedAt = Self.now()
        voiceWatcher.start(every: ConfirmTuning.voiceCheckInterval) { [weak self] in self?.listenWhenQuiet() }
    }

    private func listenWhenQuiet() {
        guard isQuiet else { return }
        voiceWatcher.stop()
        guard canListen else {
            print("[Answer] not listening: \(listenFailures >= ConfirmTuning.maxListenFailures ? "failed twice" : listener.unavailableReason)")
            return waitForTap()
        }
        phase = .listening
        listeningStartedAt = Self.now()
        let generation = generation
        listener.listen(for: ConfirmTuning.listenSeconds) { [weak self] outcome in
            guard let self, generation == self.generation else { return }
            self.heard(outcome)
        }
    }

    private func heard(_ outcome: AnswerListener.Outcome) {
        switch outcome {
        case .answer(let answer):
            respond(to: answer)
        case .noAnswer:
            noAnswers += 1
            // First silence: everything again. Then also the buttons.
            if noAnswers == 1, let data {
                ask(Spoken.confirmQuestion(data, expired: isExpired, canListen: true))
            } else {
                ask([Spoken.tapYesOrNo, Spoken.sayYesOrNo].joined(separator: " "))
            }
        case .unavailable:
            listenFailures += 1
            ask(canListen ? Spoken.sayYesOrNo : Spoken.tapOnlyYesOrNo)
        }
    }

    /// No voice answer possible: remind how to answer every so often (never leave the person in silence).
    private func waitForTap() {
        phase = .waitingForTap
        let generation = generation
        MainQueue.after(ConfirmTuning.tapReminderAfter) { [weak self] in
            guard let self, generation == self.generation, self.phase == .waitingForTap else { return }
            self.ask(Spoken.tapOnlyYesOrNo)
        }
    }

    /// VoiceOver moved: the person is using the buttons, and VoiceOver's own voice must not be heard as an answer.
    private func voiceOverFocusMoved() {
        guard phase == .listening, UIAccessibility.isVoiceOverRunning,
              Self.now() - listeningStartedAt >= ConfirmTuning.ignoreFocusChangesFor
        else { return }
        print("[Answer] stopped: VoiceOver focus moved (buttons)")
        listener.cancel()
        waitForTap()
    }

    private func respond(to answer: Answer) {
        guard let data else { return }
        finish(answer == .yes ? .confirmed(data) : .rejected)
    }

    private func finish(_ outcome: Outcome) {
        let onOutcome = onOutcome
        let keep = (data, isExpired)
        stop()
        (data, isExpired) = keep   // stays on screen until the next step replaces it
        onOutcome?(outcome)
    }

    // MARK: - Voice

    private var isQuiet: Bool {
        if let flow = guidance as? FlowGuidance {
            return flow.secondsSinceLastSpeech >= ConfirmTuning.quietBeforeListening
        }
        return Self.now() - askedAt >= 3
    }

    /// Only the category is logged, never the details.
    private func say(_ text: String, _ category: String) {
        if let flow = guidance as? FlowGuidance {
            flow.speak(text, priority: .important, category: category)
        } else {
            guidance?.speak(text)
        }
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
}
