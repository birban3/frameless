import AVFoundation
import CoreImage
import UIKit

nonisolated enum CameraStatus: Equatable, Sendable {
    case idle, running, interrupted, denied, unavailable
    /// Changing camera on the running session; `.running` again with the first frame of the new one.
    case switching
    case failed(String)
}

/// Something photographed up close: its real width and how much of the frame width it should fill.
nonisolated struct CloseUpSubject: Equatable, Sendable {
    var widthMM: Double
    var frameFill: Double
}

/// Owns the capture session. Session work runs on `sessionQueue`,
/// frames arrive on `videoQueue`; nothing heavy touches the main thread. Callbacks come back
/// to the main thread through GCD (`MainQueue`), never through a Swift Task.
///
/// The session is started once and never stopped between steps: changing camera swaps the input
/// inside begin/commitConfiguration on the running session.
///
/// Frames are delivered upright (portrait) and, on the front camera, mirrored,
/// so they match the preview: what the user "sees" is what gets analysed.
nonisolated final class CameraManager: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    /// Frames per second delivered to the analyzers.
    static let frameRate: Int32 = 15
    /// Rotation that makes buffers upright; the app is locked to portrait.
    private static let portraitAngle: CGFloat = 90
    /// A camera switch with no frame from the new camera after this long reports `.running` anyway.
    private static let switchTimeout: Double = 3
    /// Snapshot shown during a switch: scale of the last frame, and blur.
    private static let snapshotScale: CGFloat = 0.25
    private static let snapshotBlur: Double = 8

    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "frameless.camera.session")
    private let videoQueue = DispatchQueue(label: "frameless.camera.video", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private var observers: [NSObjectProtocol] = []

    // sessionQueue only
    private var input: AVCaptureDeviceInput?
    /// Inputs created ahead of time (`prepare`) or taken out by a switch, ready to go back in.
    private var spareInputs: [AVCaptureDevice.Position: AVCaptureDeviceInput] = [:]
    private var closeUp: CloseUpSubject?
    private var outputsAdded = false
    private var wantsRunning = false
    private var photoProcessors: [Int64: PhotoCaptureProcessor] = [:]
    private var statusHandler: (@MainActor @Sendable (CameraStatus) -> Void)?

    // videoQueue only
    private var frameHandler: (@Sendable (CVPixelBuffer) -> Void)?
    private var pendingFrameCaptures: [@MainActor @Sendable (UIImage?) -> Void] = []
    /// Kept for the blurred snapshot during a camera switch (one buffer out of the pool).
    private var lastPixelBuffer: CVPixelBuffer?
    /// Camera being switched to, and when the switch started: its first frame ends the switch.
    private var pendingSwitch: (position: AVCaptureDevice.Position, startedAt: TimeInterval)?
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

    /// Runs `work` on the video queue, in order with the frames (e.g. to reset an analyzer between steps).
    func performOnVideoQueue(_ work: @escaping @Sendable () -> Void) {
        videoQueue.async(execute: work)
    }

    /// Creates the input for `position` ahead of time, so switching to it later is quicker.
    func prepare(position: AVCaptureDevice.Position) {
        sessionQueue.async { [self] in
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
                  input?.device.position != position, spareInputs[position] == nil,
                  let newInput = Self.makeInput(at: position)
            else { return }
            spareInputs[position] = newInput
        }
    }

    /// Starts the session on the given camera, or switches camera on the running session.
    /// Same camera already running (ID card, second side): nothing is reconfigured.
    /// `closeUp` sets near-range focus and, if needed, zoom for a subject held close to the lens.
    func start(position: AVCaptureDevice.Position, closeUp: CloseUpSubject? = nil) {
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
            sessionQueue.suspend()
            AVCaptureDevice.requestAccess(for: .video) { [sessionQueue] _ in sessionQueue.resume() }
        }
        sessionQueue.async { [self] in
            wantsRunning = true
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return report(.denied) }
            let current = input?.device.position
            if current == position, session.isRunning {
                if closeUp != self.closeUp, let device = input?.device {
                    configureFocus(of: device, closeUp: closeUp)
                    self.closeUp = closeUp
                }
                return report(.running)
            }

            let isSwitch = session.isRunning && current != nil
            let startedAt = Self.now()
            if isSwitch {
                report(.switching)
                videoQueue.async { self.pendingSwitch = (position, startedAt) }
            }
            guard useCamera(at: position) else { return report(.unavailable) }
            if !session.isRunning { session.startRunning() }
            if let device = input?.device {
                limitFrameRate(of: device)
                configureFocus(of: device, closeUp: closeUp)
            }
            self.closeUp = closeUp
            guard session.isRunning else { return report(.failed("Session did not start")) }
            if isSwitch {
                // `.running` comes with the first frame of the new camera (captureOutput); this is the fallback.
                sessionQueue.asyncAfter(deadline: .now() + Self.switchTimeout) { self.switchTimedOut(startedAt: startedAt) }
            } else {
                report(.running)
            }
        }
    }

    func stop() {
        sessionQueue.async { [self] in
            wantsRunning = false
            if session.isRunning { session.stopRunning() }
            report(.idle)
        }
        videoQueue.async { [self] in
            lastPixelBuffer = nil
            pendingSwitch = nil
        }
    }

    /// The last frame, small and blurred, as the preview shows it: covers the preview while the camera switches.
    func blurredSnapshot(_ completion: @escaping @MainActor @Sendable (UIImage?) -> Void) {
        videoQueue.async { [self] in
            let image = lastPixelBuffer.flatMap(makeBlurredSnapshot)
            MainQueue.async { completion(image) }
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
                MainQueue.async { completion(nil) }
                return
            }
            let settings = AVCapturePhotoSettings()
            let id = settings.uniqueID
            let processor = PhotoCaptureProcessor { [weak self] image in
                if let self { sessionQueue.async { self.photoProcessors[id] = nil } }
                MainQueue.async { completion(image) }
            }
            photoProcessors[id] = processor
            photoOutput.capturePhoto(with: settings, delegate: processor)
        }
    }

    // MARK: - Configuration (sessionQueue)

    private static func makeInput(at position: AVCaptureDevice.Position) -> AVCaptureDeviceInput? {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
            .flatMap { try? AVCaptureDeviceInput(device: $0) }
    }

    private func useCamera(at position: AVCaptureDevice.Position) -> Bool {
        if input?.device.position == position { return true }
        guard let newInput = spareInputs.removeValue(forKey: position) ?? Self.makeInput(at: position) else { return false }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        // 16:9 like the screen, so the analysed frame ≈ what the preview shows.
        if session.sessionPreset != .high, session.canSetSessionPreset(.high) { session.sessionPreset = .high }
        if let input { session.removeInput(input) }
        guard session.canAddInput(newInput) else {
            if let input { session.addInput(input) }
            return false
        }
        session.addInput(newInput)
        if let input { spareInputs[input.device.position] = input }   // switching back later is quicker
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
        MainQueue.async { statusHandler(status) }
    }

    /// No frame from the new camera yet: stop waiting for it.
    private func switchTimedOut(startedAt: TimeInterval) {
        videoQueue.async { [self] in
            guard pendingSwitch?.startedAt == startedAt else { return }
            pendingSwitch = nil
            print("[Camera] switch: no frame after \(Self.switchTimeout) s")
            sessionQueue.async { self.report(.running) }
        }
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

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
        lastPixelBuffer = pixelBuffer
        if let pending = pendingSwitch, connection.inputPorts.first?.sourceDevicePosition == pending.position {
            pendingSwitch = nil
            print("[Camera] switch took \(String(format: "%.2f", Self.now() - pending.startedAt)) s")
            sessionQueue.async { self.report(.running) }
        }
        if !pendingFrameCaptures.isEmpty {
            let completions = pendingFrameCaptures
            pendingFrameCaptures.removeAll()
            var image = CIImage(cvPixelBuffer: pixelBuffer)
            if connection.isVideoMirrored { image = image.oriented(.upMirrored) }
            let photo = ciContext.createCGImage(image, from: image.extent).map { UIImage(cgImage: $0) }
            MainQueue.async { completions.forEach { $0(photo) } }
        }
        frameHandler?(pixelBuffer)
    }

    private func makeBlurredSnapshot(_ pixelBuffer: CVPixelBuffer) -> UIImage? {
        let small = CIImage(cvPixelBuffer: pixelBuffer)
            .transformed(by: CGAffineTransform(scaleX: Self.snapshotScale, y: Self.snapshotScale))
        let blurred = small.clampedToExtent().applyingGaussianBlur(sigma: Self.snapshotBlur).cropped(to: small.extent)
        return ciContext.createCGImage(blurred, from: small.extent).map { UIImage(cgImage: $0) }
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
