import AVFoundation
import AudioToolbox
import Observation
import UIKit

// MARK: - Tuning

nonisolated enum CaptureTuning {
    /// How long `ready` must stay true before the photo is taken automatically.
    static let readyHoldSeconds: Double = 0.5
    /// Photo = the next video frame (no shutter latency) instead of AVCapturePhotoOutput.
    static let photoFromVideoFrame = true
    /// Give up waiting for a photo after this long and keep guiding.
    static let photoTimeout: Double = 2
    /// Max rate of `guidance.update(_:)` calls.
    static let maxGuidanceRate: Double = 15
    /// No target for this long → `guidance.stop()` (vibration off).
    static let noTargetStopAfter: Double = 0.5
    /// Shutter sound played the moment the photo is taken (system camera shutter).
    static let shutterSound: SystemSoundID = 1108
    /// A hint missing for less than this (one jittery frame) doesn't restart its timer.
    static let hintDebounce: Double = 0.7
    /// No target for this long → speak the "no target" hint.
    static let noTargetSpeakAfter: Double = 2
    /// Min seconds between two "no target" hints.
    static let noTargetSpeakInterval: Double = 3
    /// No spoken hint in the first moment of a step. (Hints can't cut the intro anyway: it's important.)
    static let stepIntroGrace: Double = 1
    /// A hint skipped because the voice was busy is retried this often, not after its full interval.
    static let speechRetryInterval: Double = 0.5
    /// Never leave the user alone: after this many seconds of silence (and not ready), say why.
    static let silenceLimit: Double = 5

    // Photo check with Claude
    /// Photos per step before moving on anyway (the last one is kept and flagged).
    static let maxAttempts = 3
    /// While checking: a light haptic tick this often, and "Still checking." after this long.
    static let waitTickInterval: Double = 1.5
    static let stillCheckingAfter: Double = 5
    /// No `ready` for this long since the step started or the last help → ask Claude what's in the way.
    static let stuckAfter: Double = 15
    /// Min seconds between "no target" log lines.
    static let noTargetLogInterval: Double = 1

    /// A `CaptureHint` is spoken once it has lasted `after` seconds, then at most every `every` seconds.
    static func hintTiming(_ hint: CaptureHint) -> (after: Double, every: Double) {
        switch hint {
        case .faceThePhone, .raiseToEyeLevel, .lowerToEyeLevel, .holdUpright, .moreLight, .holdStill, .holdFlat, .sameSide:
            (after: 1, every: 3)
        case .glare:
            (after: 2, every: 3)
        }
    }

    /// Short, non-visual hint spoken when the target is missing.
    static func noTargetHint(for mode: CaptureMode) -> String {
        switch mode {
        case .selfie: Spoken.noFace
        case .document: Spoken.noCard
        }
    }
}

/// A photo that passed the check (or was kept after the last retake).
struct CapturedPhoto {
    let image: UIImage
    let mode: CaptureMode
    let check: CheckResult
    /// ID card: Claude's `side` if it gave one, otherwise what the camera saw.
    let cardSide: CardSide?
}

// MARK: - Controller

/// Connects camera → analyzer → guidance for one capture step, and takes the
/// photo automatically once the target has been aligned long enough.
@Observable
final class CaptureController {
    private(set) var mode: CaptureMode?
    private(set) var status: CameraStatus = .idle
    /// Latest analysis, for the debug overlay.
    private(set) var lastAnalysis: FrameAnalysis?
    /// Analysed frames per second.
    private(set) var fps: Double = 0
    private(set) var isTakingPhoto = false
    /// This step: frames with the target in place but not ready, and how often each condition blocked.
    private(set) var blockedFrames = 0
    private(set) var blockerCounts: [ReadyBlocker: Int] = [:]
    /// Waiting for the verdict on the photo just taken.
    private(set) var isChecking = false
    /// Photos taken this step, and the last verdict (for the overlay).
    private(set) var attempts = 0
    private(set) var lastVerdict: String = ""
    /// Bumped on every camera (re)start, so the preview re-applies its rotation.
    private(set) var previewRefresh = 0

    let camera = CameraManager()
    private let motion = MotionMonitor()
    private let faceAnalyzer: FaceAnalyzer
    private let documentAnalyzer = DocumentAnalyzer()
    private let checker = QualityChecker()

    @ObservationIgnored private var guidance: (any GuidanceOutput)?
    @ObservationIgnored private var onPhoto: ((CapturedPhoto) -> Void)?
    /// ID card, second side: the side already taken (seeing it again blocks the photo).
    @ObservationIgnored private var avoidSide: CardSide?
    /// ID card side the camera saw when the photo was taken.
    @ObservationIgnored private var sideAtCapture: CardSide?
    @ObservationIgnored private var hintLastSeen: TimeInterval = 0
    /// Bumped on every photo check: a verdict that isn't for the latest check is dropped.
    @ObservationIgnored private var checkID = 0
    /// Bumped on every start/stop so late frames and photos from a previous step are dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var readySince: TimeInterval?
    @ObservationIgnored private var lastGuidanceUpdate: TimeInterval = 0
    @ObservationIgnored private var lastFrameTime: TimeInterval?
    @ObservationIgnored private var lastNoTargetLog: TimeInterval = 0
    @ObservationIgnored private var noTargetSince: TimeInterval?
    @ObservationIgnored private var stoppedForNoTarget = false
    @ObservationIgnored private var lastNoTargetHint: TimeInterval = -.infinity
    @ObservationIgnored private var stepStartedAt: TimeInterval = 0
    @ObservationIgnored private var currentHint: CaptureHint?
    @ObservationIgnored private var hintSince: TimeInterval?
    @ObservationIgnored private var lastHintSpoken: TimeInterval = -.infinity
    /// Last time a hint or "no target" phrase was tried and skipped (voice busy).
    @ObservationIgnored private var lastSpeechAttempt: TimeInterval = -.infinity
    /// Fallback for guidance that can't say how long it has been silent.
    @ObservationIgnored private var lastSaidAt: TimeInterval = 0
    @ObservationIgnored private var lastHelpAt: TimeInterval = 0
    @ObservationIgnored private var isAskingForHelp = false
    @ObservationIgnored private var waitingFeedback: Task<Void, Never>?
    @ObservationIgnored private var warmedUp = false

    init() {
        faceAnalyzer = FaceAnalyzer(motion: motion)
    }

    /// Starts (or switches to) the camera for `mode`. `onPhoto` gets the photo once it's accepted
    /// (or kept after the last retake). `avoidSide`: ID card side already taken, so this one must be the other.
    func start(mode: CaptureMode, avoidSide: CardSide? = nil, guidance: any GuidanceOutput,
               onPhoto: @escaping (CapturedPhoto) -> Void) {
        logBlockerStats()
        generation += 1
        let generation = generation
        self.mode = mode
        self.avoidSide = avoidSide
        self.guidance = guidance
        self.onPhoto = onPhoto
        (guidance as? FlowGuidance)?.captureMode = mode
        resetTracking()
        stepStartedAt = Self.now()
        lastSaidAt = stepStartedAt
        lastHelpAt = stepStartedAt
        attempts = 0
        lastVerdict = ""
        if !warmedUp {
            warmedUp = true
            Task { [checker] in await checker.warmUp() }
        }

        let analyzer: any FrameAnalyzer = mode == .selfie ? faceAnalyzer : documentAnalyzer
        camera.setFrameHandler { @Sendable [weak self] pixelBuffer in
            let analysis = analyzer.analyze(pixelBuffer)
            DispatchQueue.main.async { self?.handle(analysis, generation: generation) }
        }
        camera.setStatusHandler { [weak self] status in self?.statusChanged(status) }
        switch mode {
        case .selfie:
            motion.start()
            camera.start(position: .front)
        case .document:
            motion.stop()
            // Largest accepted card = phone at its closest: that's where focus must still hold.
            camera.start(position: .back, closeUp: CloseUpSubject(widthMM: DocumentTuning.cardWidthMM,
                                                                  frameFill: DocumentTuning.maxWidth))
        }
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func stop() {
        logBlockerStats()
        stopWaitingFeedback()
        generation += 1
        mode = nil
        guidance = nil
        onPhoto = nil
        resetTracking()
        motion.stop()
        camera.setFrameHandler(nil)
        camera.stop()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Debug: take the photo now. Without a camera (Simulator) it uses a placeholder.
    func captureNow() {
        guard let mode, !isTakingPhoto, !isChecking else { return }
        if status == .running {
            takePhoto()
        } else {
            photoFeedback()
            checkPhoto(Self.placeholderImage(for: mode), mode: mode)
        }
    }

    // MARK: - Frames (main actor)

    private func handle(_ analysis: FrameAnalysis, generation: Int) {
        guard generation == self.generation, !isTakingPhoto, !isChecking, let guidance, let mode else { return }
        let now = Self.now()
        if let lastFrameTime, now > lastFrameTime {
            let instant = 1 / (now - lastFrameTime)
            fps = fps == 0 ? instant : fps * 0.8 + instant * 0.2
        }
        lastFrameTime = now
        lastAnalysis = analysis

        guard var position = analysis.position else { return noTarget(now: now) }
        noTargetSince = nil
        stoppedForNoTarget = false   // the next update() restarts the engine by itself

        // ID card, second side: the camera sees the side already taken → no photo, say so.
        var analysis = analysis
        if let avoidSide, analysis.cardSide == avoidSide {
            position.ready = false
            analysis.hint = .sameSide
            analysis.blockers.insert(.sameSide, at: 0)
            lastAnalysis = analysis
        }

        // Small tolerance so camera jitter doesn't drop frames at exactly 15 fps.
        if now - lastGuidanceUpdate >= 1 / CaptureTuning.maxGuidanceRate - 0.005 {
            guidance.update(position)
            lastGuidanceUpdate = now
        }

        guard position.ready else {
            readySince = nil
            countBlockers(analysis, position: position)
            speakHintIfStuck(analysis.hint, now: now)
            // Status with the current reason: the hint, or the direction the voice would give.
            let direction = SpeechCoach.instruction(dx: position.dx, dy: position.dy, distance: position.distance, ready: false)
            breakSilenceIfNeeded(now: now, reason: analysis.hint?.text ?? direction.text(for: mode),
                                 category: analysis.hint.map { "hint.\($0)" } ?? "direction.\(direction)")
            askForHelpIfStuck(now: now)
            return
        }
        currentHint = nil
        hintSince = nil
        sideAtCapture = analysis.cardSide
        let since = readySince ?? now
        readySince = since
        if now - since >= CaptureTuning.readyHoldSeconds {
            takePhoto()
        }
    }

    /// Something `Position` can't express blocks the photo (the voice would only say "hold still"):
    /// once it has lasted a moment, speak it, at most every few seconds.
    private func speakHintIfStuck(_ hint: CaptureHint?, now: TimeInterval) {
        guard let hint else {
            // One jittery frame without the hint doesn't restart its timer.
            if now - hintLastSeen > CaptureTuning.hintDebounce {
                currentHint = nil
                hintSince = nil
            }
            return
        }
        hintLastSeen = now
        if hint != currentHint {
            currentHint = hint
            hintSince = now
        }
        let timing = CaptureTuning.hintTiming(hint)
        guard now - (hintSince ?? now) >= timing.after,
              now - stepStartedAt >= CaptureTuning.stepIntroGrace,
              now - lastHintSpoken >= timing.every,
              now - lastSpeechAttempt >= CaptureTuning.speechRetryInterval
        else { return }
        // Only a phrase actually said starts the "every" interval; a skipped one is retried soon.
        if say(hint.text, .hint, "hint.\(hint)") { lastHintSpoken = now } else { lastSpeechAttempt = now }
    }

    /// No face / document in frame: no update(); stop the vibration after a moment,
    /// then give a short spoken hint, repeated at most every few seconds.
    private func noTarget(now: TimeInterval) {
        readySince = nil
        currentHint = nil
        hintSince = nil
        let since = noTargetSince ?? now
        noTargetSince = since
        let elapsed = now - since

        if elapsed >= CaptureTuning.noTargetStopAfter, !stoppedForNoTarget {
            stoppedForNoTarget = true
            guidance?.stop()
        }
        if let mode {
            if elapsed >= CaptureTuning.noTargetSpeakAfter,
               now - stepStartedAt >= CaptureTuning.stepIntroGrace,
               now - lastNoTargetHint >= CaptureTuning.noTargetSpeakInterval,
               now - lastSpeechAttempt >= CaptureTuning.speechRetryInterval {
                if say(CaptureTuning.noTargetHint(for: mode), .hint, "hint.noTarget") {
                    lastNoTargetHint = now
                } else {
                    lastSpeechAttempt = now
                }
            }
            breakSilenceIfNeeded(now: now, reason: CaptureTuning.noTargetHint(for: mode), category: "hint.noTarget")
            askForHelpIfStuck(now: now)
        }

        guard now - lastNoTargetLog >= CaptureTuning.noTargetLogInterval else { return }
        lastNoTargetLog = now
        print("[Capture] noTarget (\(mode?.rawValue ?? "-")) for \(String(format: "%.1f", elapsed)) s")
    }

    /// Never leave the user alone: after `silenceLimit` seconds without a word, say what's going on.
    private func breakSilenceIfNeeded(now: TimeInterval, reason: String, category: String) {
        guard now - stepStartedAt >= CaptureTuning.stepIntroGrace,
              secondsSinceLastSpeech(now: now) >= CaptureTuning.silenceLimit
        else { return }
        say(reason, .hint, "silence.\(category)")
    }

    // MARK: - Speech

    /// `category` goes to the `[Voice]` log instead of the text (never personal data).
    /// false = skipped because the voice is busy with something more important.
    @discardableResult
    private func say(_ text: String, _ priority: SpeechPriority, _ category: String) -> Bool {
        let said: Bool
        if let guidance = guidance as? FlowGuidance {
            said = guidance.speak(text, priority: priority, category: category)
        } else {
            guidance?.speak(text)
            said = true
        }
        if said { lastSaidAt = Self.now() }
        return said
    }

    private func secondsSinceLastSpeech(now: TimeInterval) -> TimeInterval {
        (guidance as? FlowGuidance)?.secondsSinceLastSpeech ?? now - lastSaidAt
    }

    // MARK: - Diagnostics

    /// Only frames where the target is in place: what's keeping `ready` false.
    private func countBlockers(_ analysis: FrameAnalysis, position: Position) {
        let tolerance = analysis.tolerance
        guard abs(position.dx) < tolerance, abs(position.dy) < tolerance, abs(position.distance) < tolerance,
              !analysis.blockers.isEmpty
        else { return }
        blockedFrames += 1
        for blocker in analysis.blockers { blockerCounts[blocker, default: 0] += 1 }
    }

    /// Most frequent blockers this step, e.g. "quality 62% · pitch 20%".
    var blockerSummary: String {
        guard blockedFrames > 0 else { return "" }
        return blockerCounts.sorted { $0.value > $1.value }.prefix(3)
            .map { "\($0.key.rawValue) \(100 * $0.value / blockedFrames)%" }
            .joined(separator: " · ")
    }

    private func logBlockerStats() {
        guard let mode, blockedFrames > 0 else { return }
        print("[Capture] \(mode.rawValue): in place but blocked for \(blockedFrames) frames — \(blockerSummary)")
    }

    // MARK: - Photo

    private func takePhoto() {
        guard let mode, !isTakingPhoto else { return }
        isTakingPhoto = true
        readySince = nil
        photoFeedback()
        let generation = generation
        let completion: @MainActor @Sendable (UIImage?) -> Void = { [weak self] image in
            self?.didTakePhoto(image, mode: mode, generation: generation)
        }
        if CaptureTuning.photoFromVideoFrame {
            camera.captureFrame(completion)
        } else {
            camera.capturePhoto(completion)
        }
        // Never stay stuck waiting for a photo that won't come.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(CaptureTuning.photoTimeout))
            self?.photoTimedOut(generation: generation)
        }
    }

    /// The moment of the photo, in this order: shutter sound, double lockOn vibration
    /// (then `checkPhoto` says "Photo taken. Checking it, one moment.").
    private func photoFeedback() {
        AudioServicesPlaySystemSound(CaptureTuning.shutterSound)
        guidance?.lockOn()
    }

    private func didTakePhoto(_ image: UIImage?, mode: CaptureMode, generation: Int) {
        guard generation == self.generation, isTakingPhoto else { return }
        isTakingPhoto = false
        guard let image else {
            print("[Capture] photo failed, keep guiding")
            return
        }
        checkPhoto(image, mode: mode)
    }

    // MARK: - Check with Claude

    /// Every photo goes to Claude (or the local rules offline): accept, or retake up to `maxAttempts`.
    private func checkPhoto(_ image: UIImage, mode: CaptureMode) {
        isChecking = true
        attempts += 1
        say(Spoken.photoTakenChecking, .important, "check.taken")
        startWaitingFeedback()
        let generation = generation
        checkID += 1
        let checkID = checkID
        Task { [weak self, checker] in
            let result = await checker.check(image: image, mode: mode, context: .captured)
            self?.photoChecked(result, image: image, mode: mode, generation: generation, checkID: checkID)
        }
    }

    private func photoChecked(_ result: CheckResult, image: UIImage, mode: CaptureMode, generation: Int, checkID: Int) {
        // Started over meanwhile, or not the latest check: drop it.
        guard generation == self.generation, checkID == self.checkID, isChecking else { return }
        stopWaitingFeedback()
        isChecking = false
        var result = result
        // ID card side: Claude's answer first, what the camera saw otherwise.
        let side = result.verdict.details.side.flatMap(CardSide.init(rawValue:)) ?? (mode == .document ? sideAtCapture : nil)
        if let avoidSide, side == avoidSide {
            result.verdict.ok = false
            result.verdict.problem = "same_side"
            result.verdict.action = Spoken.sameSide
        }
        let verdict = result.verdict
        lastVerdict = "\(result.offline ? "offline" : "Claude"): \(verdict.ok ? "ok" : verdict.problem ?? "not ok")"
            + (side.map { " \($0.rawValue)" } ?? "") + " (try \(attempts))"
        let prefix = result.offline ? [Spoken.offlineCheck] : []
        let photo = CapturedPhoto(image: image, mode: mode, check: result, cardSide: side)

        if verdict.ok {
            say((prefix + [Spoken.photoAccepted]).joined(separator: " "), .important, "verdict.ok")
            onPhoto?(photo)
        } else if attempts < CaptureTuning.maxAttempts {
            say((prefix + [verdict.action, Spoken.tryAgain]).joined(separator: " "), .important,
                "verdict.retake.\(verdict.problem ?? "other")")
            // Retake: guidance resumes with the next frame.
            readySince = nil
            lastHelpAt = Self.now()
        } else {
            say((prefix + [verdict.action, Spoken.movingOn]).joined(separator: " "), .important,
                "verdict.movingOn.\(verdict.problem ?? "other")")
            onPhoto?(photo)
        }
    }

    /// While waiting for the verdict: a light tick every 1.5 s, and "Still checking." once after 5 s.
    private func startWaitingFeedback() {
        waitingFeedback?.cancel()
        waitingFeedback = Task { [weak self] in
            let started = Self.now()
            var saidStillChecking = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(CaptureTuning.waitTickInterval))
                guard !Task.isCancelled, let self else { return }
                (self.guidance as? FlowGuidance)?.waitingTick()
                if !saidStillChecking, Self.now() - started >= CaptureTuning.stillCheckingAfter {
                    saidStillChecking = true
                    self.say(Spoken.stillChecking, .important, "check.still")
                }
            }
        }
    }

    private func stopWaitingFeedback() {
        waitingFeedback?.cancel()
        waitingFeedback = nil
    }

    /// No photo for `stuckAfter` seconds: send the current frame to Claude and say what's in the way.
    /// Guidance goes on meanwhile.
    private func askForHelpIfStuck(now: TimeInterval) {
        guard !isAskingForHelp, now - lastHelpAt >= CaptureTuning.stuckAfter, let mode else { return }
        isAskingForHelp = true
        lastHelpAt = now
        let generation = generation
        camera.captureFrame { [weak self] frame in
            guard let self else { return }
            guard let frame, generation == self.generation else {
                self.isAskingForHelp = false
                return
            }
            Task { [weak self, checker] in
                let result = await checker.check(image: frame, mode: mode, context: .stuck)
                self?.helpArrived(result, generation: generation)
            }
        }
    }

    private func helpArrived(_ result: CheckResult, generation: Int) {
        guard generation == self.generation else { return }
        isAskingForHelp = false
        lastHelpAt = Self.now()
        // A photo was taken meanwhile, or the frame itself was fine: nothing to add.
        guard !isChecking, !isTakingPhoto, !result.verdict.ok else { return }
        let prefix = result.offline ? [Spoken.offlineCheck] : []
        say((prefix + [result.verdict.action]).joined(separator: " "), .important, "help.stuck.\(result.verdict.problem ?? "other")")
    }

    private func photoTimedOut(generation: Int) {
        guard generation == self.generation, isTakingPhoto else { return }
        isTakingPhoto = false
        print("[Capture] photo timed out, keep guiding")
    }

    // MARK: - Status

    private func statusChanged(_ newStatus: CameraStatus) {
        if newStatus == .running { previewRefresh += 1 }
        guard newStatus != status else { return }
        status = newStatus
        print("[Capture] camera \(newStatus)")
        if newStatus == .denied {
            say(Spoken.cameraOff, .important, "camera.denied")
        }
    }

    private static func placeholderImage(for mode: CaptureMode) -> UIImage {
        let size = CGSize(width: 600, height: mode == .selfie ? 800 : 380)
        return UIGraphicsImageRenderer(size: size).image { context in
            UIColor.systemGray.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            (mode.rawValue.uppercased() as NSString).draw(
                at: CGPoint(x: 24, y: 24),
                withAttributes: [.font: UIFont.boldSystemFont(ofSize: 48), .foregroundColor: UIColor.white]
            )
        }
    }

    private func resetTracking() {
        isTakingPhoto = false
        isChecking = false
        isAskingForHelp = false
        readySince = nil
        noTargetSince = nil
        stoppedForNoTarget = false
        currentHint = nil
        hintSince = nil
        sideAtCapture = nil
        lastFrameTime = nil
        lastAnalysis = nil
        fps = 0
        blockedFrames = 0
        blockerCounts = [:]
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
}
