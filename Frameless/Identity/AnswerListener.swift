import AVFoundation
import Speech

nonisolated enum Answer: Sendable {
    case yes, no

    /// Any "no" word wins ("not correct" is a no); then any "yes" word.
    static func find(in text: String) -> Answer? {
        let words = Set(text.lowercased().split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: ["no", "nope", "wrong", "incorrect", "not"]) { return .no }
        if !words.isDisjoint(with: ["yes", "yeah", "yea", "ya", "yah", "yep", "yup", "correct", "right", "sure", "okay", "ok"]) {
            return .yes
        }
        return nil
    }
}

/// Listens for a spoken "yes" or "no". Recognition runs on the phone only: no audio leaves it.
/// Callbacks come back on the main queue through GCD (see `MainQueue`); nothing personal is logged.
final class AnswerListener {
    enum Outcome { case answer(Answer), noAnswer, unavailable }

    private(set) var isListening = false
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: Spoken.language))
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var completion: ((Outcome) -> Void)?
    /// Bumped on every listen/cancel: late callbacks from an earlier one are dropped.
    private var listenID = 0

    /// Speech recognition on this phone, and both permissions granted.
    var canListen: Bool {
        guard let recognizer, recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else { return false }
        return SFSpeechRecognizer.authorizationStatus() == .authorized && AVAudioApplication.shared.recordPermission == .granted
    }

    /// Why `canListen` is false, for the log.
    var unavailableReason: String {
        guard let recognizer else { return "no recognizer for \(Spoken.language)" }
        if !recognizer.supportsOnDeviceRecognition { return "no on-device recognition" }
        if !recognizer.isAvailable { return "recognizer not available right now" }
        if SFSpeechRecognizer.authorizationStatus() != .authorized { return "speech recognition not allowed" }
        if AVAudioApplication.shared.recordPermission != .granted { return "microphone not allowed" }
        return "available"
    }

    /// Asks for speech recognition and microphone access the first time (system alerts). `done(canListen)`.
    func requestPermissions(_ done: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard recognizer?.supportsOnDeviceRecognition == true else { return done(false) }
        AnswerPermissions.request { _ in MainQueue.async { [weak self] in done(self?.canListen ?? false) } }
    }

    /// Listens for up to `seconds`; stops at the first "yes" or "no".
    func listen(for seconds: Double, _ completion: @escaping (Outcome) -> Void) {
        cancel()
        guard canListen, let recognizer else { return completion(.unavailable) }
        listenID += 1
        let id = listenID
        do {
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
            try AVAudioSession.sharedInstance().setActive(true)
            let engine = AVAudioEngine()
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.taskHint = .confirmation
            request.contextualStrings = ["yes", "no"]
            let format = engine.inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw ListenError.noMicrophone }
            AnswerAudio.installTap(on: engine.inputNode, format: format, feeding: RequestBox(request))
            engine.prepare()
            try engine.start()
            self.engine = engine
            self.request = request
            self.completion = completion
            isListening = true
            task = AnswerAudio.recognize(with: recognizer, request) { [weak self] text, isFinal in
                let listener = self
                MainQueue.async { listener?.heard(text, isFinal: isFinal, id: id) }
            }
            MainQueue.after(seconds) { [weak self] in self?.timedOut(id: id) }
            print("[Answer] listening")
        } catch {
            print("[Answer] can't listen: \(error)")
            finish(nil)
            completion(.unavailable)
        }
    }

    /// Stops listening without an outcome (e.g. a button was tapped).
    func cancel() {
        finish(nil)
    }

    private func heard(_ text: String, isFinal: Bool, id: Int) {
        guard id == listenID, isListening else { return }
        if let answer = Answer.find(in: text) {
            print("[Answer] heard \(answer)")
            finish(.answer(answer))
        } else if isFinal {
            finish(.noAnswer)
        }
    }

    private func timedOut(id: Int) {
        guard id == listenID, isListening else { return }
        print("[Answer] no answer")
        finish(.noAnswer)
    }

    /// Microphone off, voice back to normal, then the outcome (if any).
    private func finish(_ outcome: Outcome?) {
        listenID += 1
        let completion = self.completion
        self.completion = nil
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        request?.endAudio()
        task?.cancel()
        engine = nil
        request = nil
        task = nil
        if isListening {
            isListening = false
            try? SpeechCoach.useAudioSessionForSpeech()
        }
        if let outcome { completion?(outcome) }
    }

    private enum ListenError: Error { case noMicrophone }
}

// MARK: - Off the main actor

/// The recognition request, handed to the audio thread (`append` is safe from there).
private nonisolated final class RequestBox: @unchecked Sendable {
    let request: SFSpeechAudioBufferRecognitionRequest
    init(_ request: SFSpeechAudioBufferRecognitionRequest) { self.request = request }
}

/// Closures for Speech and AVAudioEngine are made here, outside the main actor: they are called on
/// their own threads, and a main-actor closure there would stop the app on Swift 6's isolation check.
private nonisolated enum AnswerAudio {
    static func installTap(on node: AVAudioInputNode, format: AVAudioFormat, feeding box: RequestBox) {
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in box.request.append(buffer) }
    }

    static func recognize(with recognizer: SFSpeechRecognizer, _ request: SFSpeechAudioBufferRecognitionRequest,
                          onText: @escaping @Sendable (String, Bool) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            if let result {
                onText(result.bestTranscription.formattedString, result.isFinal)
            } else if error != nil {
                onText("", true)
            }
        }
    }
}

private nonisolated enum AnswerPermissions {
    static func request(_ done: @escaping @Sendable (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            guard status == .authorized else { return done(false) }
            AVAudioApplication.requestRecordPermission { granted in done(granted) }
        }
    }
}
