import AVFoundation
import Observation
import UIKit

// MARK: - Tuning

nonisolated enum CaptureTuning {
    /// How long `ready` must stay true before the photo is taken automatically.
    static let readyHoldSeconds: Double = 0.5
    /// Max rate of `guidance.update(_:)` calls.
    static let maxGuidanceRate: Double = 15
    /// No target for this long → `guidance.stop()` (vibration off).
    static let noTargetStopAfter: Double = 0.5
    /// No target for this long → speak the "no target" hint.
    static let noTargetSpeakAfter: Double = 2
    /// Min seconds between two "no target" hints.
    static let noTargetSpeakInterval: Double = 3
    /// No spoken hint before this many seconds into a step, so the step intro isn't cut off.
    static let stepIntroGrace: Double = 4
    /// Min seconds between "no target" log lines.
    static let noTargetLogInterval: Double = 1
    /// A `CaptureHint` is spoken once it has lasted `after` seconds, then at most every `every` seconds.
    static func hintTiming(_ hint: CaptureHint) -> (after: Double, every: Double) {
        switch hint {
        case .turnFace, .holdFlat: (after: 1.5, every: 4)
        case .glare, .backSide: (after: 2, every: 3)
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

    let camera = CameraManager()
    private let faceAnalyzer = FaceAnalyzer()
    private let documentAnalyzer = DocumentAnalyzer()

    @ObservationIgnored private var guidance: (any GuidanceOutput)?
    @ObservationIgnored private var onPhoto: ((UIImage, CaptureMode) -> Void)?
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

    /// Starts (or switches to) the camera for `mode`. `onPhoto` gets the captured photo.
    func start(mode: CaptureMode, guidance: any GuidanceOutput, onPhoto: @escaping (UIImage, CaptureMode) -> Void) {
        generation += 1
        let generation = generation
        self.mode = mode
        self.guidance = guidance
        self.onPhoto = onPhoto
        (guidance as? CaptureModeAware)?.captureMode = mode
        resetTracking()
        stepStartedAt = ProcessInfo.processInfo.systemUptime

        let analyzer: any FrameAnalyzer = mode == .selfie ? faceAnalyzer : documentAnalyzer
        camera.setFrameHandler { @Sendable [weak self] pixelBuffer in
            let analysis = analyzer.analyze(pixelBuffer)
            DispatchQueue.main.async { self?.handle(analysis, generation: generation) }
        }
        camera.setStatusHandler { [weak self] status in self?.statusChanged(status) }
        switch mode {
        case .selfie:
            camera.start(position: .front)
        case .document:
            // Largest accepted card = phone at its closest: that's where focus must still hold.
            camera.start(position: .back, closeUp: CloseUpSubject(widthMM: DocumentTuning.cardWidthMM,
                                                                  frameFill: DocumentTuning.maxWidth))
        }
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func stop() {
        generation += 1
        mode = nil
        guidance = nil
        onPhoto = nil
        resetTracking()
        camera.setFrameHandler(nil)
        camera.stop()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Debug: take the photo now. Without a camera (Simulator) it uses a placeholder.
    func captureNow() {
        guard let mode, !isTakingPhoto else { return }
        if status == .running {
            takePhoto()
        } else {
            onPhoto?(Self.placeholderImage(for: mode), mode)
        }
    }

    // MARK: - Frames (main actor)

    private func handle(_ analysis: FrameAnalysis, generation: Int) {
        guard generation == self.generation, !isTakingPhoto, let guidance else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let lastFrameTime, now > lastFrameTime {
            let instant = 1 / (now - lastFrameTime)
            fps = fps == 0 ? instant : fps * 0.8 + instant * 0.2
        }
        lastFrameTime = now
        lastAnalysis = analysis

        guard let position = analysis.position else { return noTarget(now: now) }
        noTargetSince = nil
        stoppedForNoTarget = false   // the next update() restarts B's engine by itself

        // Small tolerance so camera jitter doesn't drop frames at exactly 15 fps.
        if now - lastGuidanceUpdate >= 1 / CaptureTuning.maxGuidanceRate - 0.005 {
            guidance.update(position)
            lastGuidanceUpdate = now
        }

        guard position.ready else {
            readySince = nil
            speakHintIfStuck(analysis.hint, now: now)
            return
        }
        currentHint = nil
        hintSince = nil
        let since = readySince ?? now
        readySince = since
        if now - since >= CaptureTuning.readyHoldSeconds {
            takePhoto()
        }
    }

    /// Something `Position` can't express blocks the photo (B would only say "hold still"):
    /// once it has lasted a moment, speak it, at most every few seconds.
    private func speakHintIfStuck(_ hint: CaptureHint?, now: TimeInterval) {
        guard let hint else {
            currentHint = nil
            hintSince = nil
            return
        }
        if hint != currentHint {
            currentHint = hint
            hintSince = now
        }
        let timing = CaptureTuning.hintTiming(hint)
        guard now - (hintSince ?? now) >= timing.after,
              now - stepStartedAt >= CaptureTuning.stepIntroGrace,
              now - lastHintSpoken >= timing.every
        else { return }
        lastHintSpoken = now
        guidance?.speak(hint.text)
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
        if elapsed >= CaptureTuning.noTargetSpeakAfter,
           now - stepStartedAt >= CaptureTuning.stepIntroGrace,
           now - lastNoTargetHint >= CaptureTuning.noTargetSpeakInterval,
           let mode {
            lastNoTargetHint = now
            guidance?.speak(CaptureTuning.noTargetHint(for: mode))
        }

        guard now - lastNoTargetLog >= CaptureTuning.noTargetLogInterval else { return }
        lastNoTargetLog = now
        print("[Capture] noTarget (\(mode?.rawValue ?? "-")) for \(String(format: "%.1f", elapsed)) s")
    }

    // MARK: - Photo

    private func takePhoto() {
        guard let mode, !isTakingPhoto else { return }
        isTakingPhoto = true
        readySince = nil
        guidance?.lockOn()
        let generation = generation
        camera.capturePhoto { [weak self] image in
            self?.didTakePhoto(image, mode: mode, generation: generation)
        }
    }

    private func didTakePhoto(_ image: UIImage?, mode: CaptureMode, generation: Int) {
        guard generation == self.generation else { return }
        isTakingPhoto = false
        guard let image else {
            print("[Capture] photo failed, keep guiding")
            return
        }
        onPhoto?(image, mode)
    }

    // MARK: - Status

    private func statusChanged(_ newStatus: CameraStatus) {
        guard newStatus != status else { return }
        status = newStatus
        print("[Capture] camera \(newStatus)")
        if newStatus == .denied {
            guidance?.speak(Spoken.cameraOff)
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
        readySince = nil
        noTargetSince = nil
        stoppedForNoTarget = false
        currentHint = nil
        hintSince = nil
        lastFrameTime = nil
        lastAnalysis = nil
        fps = 0
    }
}
