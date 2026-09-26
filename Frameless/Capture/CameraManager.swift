import AVFoundation
import UIKit

nonisolated enum CameraStatus: Equatable, Sendable {
    case idle, running, interrupted, denied, unavailable
    case failed(String)
}

/// Owns the capture session. Session work runs on `sessionQueue`,
/// frames arrive on `videoQueue`; nothing heavy touches the main thread.
///
/// Frames are delivered upright (portrait) and, on the front camera, mirrored,
/// so they match the preview: what the user "sees" is what gets analysed.
nonisolated final class CameraManager: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// Frames per second delivered to the analyzers.
    static let frameRate: Int32 = 15
    /// Rotation that makes buffers upright; the app is locked to portrait.
    private static let portraitAngle: CGFloat = 90

    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "frameless.camera.session")
    private let videoQueue = DispatchQueue(label: "frameless.camera.video", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private var observers: [NSObjectProtocol] = []

    // sessionQueue only
    private var input: AVCaptureDeviceInput?
    private var outputsAdded = false
    private var wantsRunning = false
    private var photoProcessors: [Int64: PhotoCaptureProcessor] = [:]
    private var statusHandler: (@MainActor @Sendable (CameraStatus) -> Void)?

    // videoQueue only
    private var frameHandler: (@Sendable (CVPixelBuffer) -> Void)?

    override init() {
        super.init()
        observeSession()
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: - Public API

    /// Status changes, delivered on the main actor.
    func setStatusHandler(_ handler: (@MainActor @Sendable (CameraStatus) -> Void)?) {
        sessionQueue.async { self.statusHandler = handler }
    }

    /// Called on the video queue for every frame that isn't dropped.
    func setFrameHandler(_ handler: (@Sendable (CVPixelBuffer) -> Void)?) {
        videoQueue.async { self.frameHandler = handler }
    }

    /// Starts the session on the given camera, or switches camera if it's already running.
    func start(position: AVCaptureDevice.Position) {
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            sessionQueue.suspend()
            AVCaptureDevice.requestAccess(for: .video) { [sessionQueue] _ in sessionQueue.resume() }
        }
        sessionQueue.async { [self] in
            wantsRunning = true
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return report(.denied) }
            guard useCamera(at: position) else { return report(.unavailable) }
            if !session.isRunning { session.startRunning() }
            if let device = input?.device { limitFrameRate(of: device) }
            report(session.isRunning ? .running : .failed("Session did not start"))
        }
    }

    func stop() {
        sessionQueue.async { [self] in
            wantsRunning = false
            if session.isRunning { session.stopRunning() }
            report(.idle)
        }
    }

    /// Takes a full-quality photo. `completion` gets nil if the camera isn't running.
    func capturePhoto(_ completion: @escaping @MainActor @Sendable (UIImage?) -> Void) {
        sessionQueue.async { [self] in
            guard session.isRunning, photoOutput.connection(with: .video) != nil else {
                Task { @MainActor in completion(nil) }
                return
            }
            let settings = AVCapturePhotoSettings()
            let id = settings.uniqueID
            let processor = PhotoCaptureProcessor { [weak self] image in
                if let self { sessionQueue.async { self.photoProcessors[id] = nil } }
                Task { @MainActor in completion(image) }
            }
            photoProcessors[id] = processor
            photoOutput.capturePhoto(with: settings, delegate: processor)
        }
    }

    // MARK: - Configuration (sessionQueue)

    private func useCamera(at position: AVCaptureDevice.Position) -> Bool {
        if input?.device.position == position { return true }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
              let newInput = try? AVCaptureDeviceInput(device: device)
        else { return false }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        // 16:9 like the screen, so the analysed frame ≈ what the preview shows.
        if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
        if let input { session.removeInput(input) }
        guard session.canAddInput(newInput) else {
            if let input { session.addInput(input) }
            return false
        }
        session.addInput(newInput)
        input = newInput

        if !outputsAdded {
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
            guard session.canAddOutput(videoOutput), session.canAddOutput(photoOutput) else { return false }
            session.addOutput(videoOutput)
            session.addOutput(photoOutput)
            outputsAdded = true
        }

        if let connection = videoOutput.connection(with: .video) {
            setPortrait(connection)
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = position == .front   // like the preview
            }
        }
        if let connection = photoOutput.connection(with: .video) {
            setPortrait(connection)
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false                 // saved photo is the real, unmirrored image
            }
        }
        return true
    }

    private func setPortrait(_ connection: AVCaptureConnection) {
        if connection.isVideoRotationAngleSupported(Self.portraitAngle) {
            connection.videoRotationAngle = Self.portraitAngle
        }
    }

    /// Caps the camera at `frameRate` fps. Session/preset changes reset this, so it runs after each start.
    private func limitFrameRate(of device: AVCaptureDevice) {
        let fps = Double(Self.frameRate)
        guard device.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= fps && fps <= $0.maxFrameRate })
        else { return }
        do {
            try device.lockForConfiguration()
            let duration = CMTime(value: 1, timescale: Self.frameRate)
            device.activeVideoMaxFrameDuration = duration   // max first: min ≤ max must hold at every step
            device.activeVideoMinFrameDuration = duration
            device.unlockForConfiguration()
        } catch {
            print("[Camera] can't set frame rate: \(error)")
        }
    }

    private func report(_ status: CameraStatus) {
        guard let statusHandler else { return }
        Task { @MainActor in statusHandler(status) }
    }

    // MARK: - Interruptions

    private func observeSession() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: nil) { [weak self] note in
                let reason = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int)
                    .flatMap(AVCaptureSession.InterruptionReason.init(rawValue:))
                print("[Camera] interrupted, reason \(reason.map { "\($0.rawValue)" } ?? "?")")
                guard let self else { return }
                sessionQueue.async { self.report(.interrupted) }
            },
            center.addObserver(forName: AVCaptureSession.interruptionEndedNotification, object: session, queue: nil) { [weak self] _ in
                print("[Camera] interruption ended")
                guard let self else { return }
                sessionQueue.async { self.resumeIfNeeded() }
            },
            center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: nil) { [weak self] note in
                let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
                print("[Camera] runtime error: \(error?.localizedDescription ?? "unknown")")
                let reset = error?.code == .mediaServicesWereReset
                let message = error?.localizedDescription ?? "Camera error"
                guard let self else { return }
                sessionQueue.async {
                    if reset { self.resumeIfNeeded() } else { self.report(.failed(message)) }
                }
            },
        ]
    }

    private func resumeIfNeeded() {
        guard wantsRunning else { return }
        if !session.isRunning { session.startRunning() }
        report(session.isRunning ? .running : .interrupted)
    }

    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate (videoQueue)

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let frameHandler, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        frameHandler(pixelBuffer)
    }
}

/// Keeps one photo request alive until AVFoundation is done with it.
private nonisolated final class PhotoCaptureProcessor: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let completion: @Sendable (UIImage?) -> Void
    private var image: UIImage?

    init(completion: @escaping @Sendable (UIImage?) -> Void) {
        self.completion = completion
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error { print("[Camera] photo failed: \(error)") }
        image = photo.fileDataRepresentation().flatMap(UIImage.init(data:))
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        completion(image)
    }
}
