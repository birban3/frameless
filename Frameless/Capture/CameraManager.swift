import AVFoundation
import CoreImage
import UIKit

nonisolated enum CameraStatus: Equatable, Sendable {
    case idle, running, interrupted, denied, unavailable
    case failed(String)
}

/// Something photographed up close: its real width and how much of the frame width it should fill.
nonisolated struct CloseUpSubject: Sendable {
    var widthMM: Double
    var frameFill: Double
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
    private var pendingFrameCaptures: [@MainActor @Sendable (UIImage?) -> Void] = []
    private let ciContext = CIContext()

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
    /// `closeUp` sets near-range focus and, if needed, zoom for a subject held close to the lens.
    func start(position: AVCaptureDevice.Position, closeUp: CloseUpSubject? = nil) {
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            sessionQueue.suspend()
            AVCaptureDevice.requestAccess(for: .video) { [sessionQueue] _ in sessionQueue.resume() }
        }
        sessionQueue.async { [self] in
            wantsRunning = true
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return report(.denied) }
            guard useCamera(at: position) else { return report(.unavailable) }
            if !session.isRunning { session.startRunning() }
            if let device = input?.device {
                limitFrameRate(of: device)
                configureFocus(of: device, closeUp: closeUp)
            }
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

    /// Turns the next video frame into the photo: no shutter latency, and it's the frame that was
    /// just analysed as ready. Unmirrored on the front camera, like a normal photo.
    func captureFrame(_ completion: @escaping @MainActor @Sendable (UIImage?) -> Void) {
        videoQueue.async { self.pendingFrameCaptures.append(completion) }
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

    /// Continuous autofocus, restricted to near range for close-ups. If the subject would have to be
    /// closer than the lens can focus to fill the frame, zoom in so the user holds the phone farther away
    /// (same idea as Apple's AVCamBarcode sample).
    private func configureFocus(of device: AVCaptureDevice, closeUp: CloseUpSubject?) {
        var zoom = 1.0
        if let closeUp, device.minimumFocusDistance > 0 {
            // videoFieldOfView is along the sensor's long side; the portrait frame width is its short side.
            let dimensions = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            let shortToLong = Double(min(dimensions.width, dimensions.height)) / Double(max(dimensions.width, dimensions.height))
            let longFOV = Double(device.activeFormat.videoFieldOfView) * .pi / 180
            let widthFOV = 2 * atan(tan(longFOV / 2) * shortToLong)
            let frameWidthMM = closeUp.widthMM / closeUp.frameFill
            let subjectDistanceMM = frameWidthMM / (2 * tan(widthFOV / 2))
            zoom = max(1, Double(device.minimumFocusDistance) / subjectDistanceMM)
        }
        do {
            try device.lockForConfiguration()
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isAutoFocusRangeRestrictionSupported {
                device.autoFocusRangeRestriction = closeUp == nil ? .none : .near
            }
            device.videoZoomFactor = CGFloat(min(zoom, Double(device.activeFormat.videoMaxZoomFactor), 3))
            device.unlockForConfiguration()
            print("[Camera] zoom \(String(format: "%.2f", device.videoZoomFactor)), min focus \(device.minimumFocusDistance) mm")
        } catch {
            print("[Camera] can't configure focus: \(error)")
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
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if !pendingFrameCaptures.isEmpty {
            let completions = pendingFrameCaptures
            pendingFrameCaptures.removeAll()
            var image = CIImage(cvPixelBuffer: pixelBuffer)
            if connection.isVideoMirrored { image = image.oriented(.upMirrored) }
            let photo = ciContext.createCGImage(image, from: image.extent).map { UIImage(cgImage: $0) }
            Task { @MainActor in completions.forEach { $0(photo) } }
        }
        frameHandler?(pixelBuffer)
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
