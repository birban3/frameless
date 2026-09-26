import CoreGraphics
import CoreVideo
import Vision

// MARK: - Tuning

/// Selfie tuning. Coordinates are normalized to the frame as the user sees it
/// (front camera, mirrored), origin top-left.
///
/// Position: dx / dy / distance are exactly 0 while the face centre is in the central zone, the
/// whole face is inside the frame and its width is in range; they grow only outside that.
/// (B's voice moves to the next axis only inside its 0.1 dead zone, so a zone instead of a point
/// also lets it get past "closer / farther".)
nonisolated enum FaceTuning {
    // Zone
    /// Face centre, horizontally: the central 35% of the frame…
    static let centerX: ClosedRange<Double> = 0.325...0.675
    /// …and vertically (0 = top).
    static let centerY: ClosedRange<Double> = 0.35...0.55
    /// Space kept free on every edge of the frame.
    static let edgeMargin: Double = 0.05
    /// Vision's box stops at the eyebrows and is tight on the sides: grow it by this fraction of
    /// its size on every side, so forehead, chin and ears count as "the whole face".
    static let facePadding: Double = 0.25
    /// Face width (Vision box, fraction of the frame width): below = too small to read, above = too close.
    static let minWidth: Double = 0.28
    static let maxWidth: Double = 0.6
    /// How far outside the zone maps to ±1 on dx / dy.
    static let edgeRange: Double = 0.25
    /// How far outside [minWidth, maxWidth] maps to ±1 on distance.
    static let sizeRange: Double = 0.25
    /// |dx|, |dy|, |distance| must all be below this for `ready`.
    static let alignedTolerance: Double = 0.12

    // Ready: loose enough for a phone held by hand. The overlay's "blocked by" shows which one bites.
    /// Head turned left/right, tilted sideways, up/down (degrees).
    static let maxYawDegrees: Double = 20
    static let maxRollDegrees: Double = 20
    /// (12° blocked 42% of the in-place frames: loosened.)
    static let maxPitchDegrees: Double = 15
    /// Sign of Vision's pitch when the phone is BELOW eye level (face seen from below). Flip if the test says otherwise.
    static let pitchSignWhenPhoneLow: Double = -1
    /// Phone's long axis away from vertical (CoreMotion gravity), degrees. (15° blocked 85% of in-place frames.)
    static let maxTiltFromUprightDegrees: Double = 20
    /// Phone rotation speed (rad/s): above it the hand is moving and the photo would blur.
    static let maxRotationRate: Double = 0.8
    /// Min `faceCaptureQuality` (0…1): only rejects really bad frames. Apple defines the score for comparing
    /// frames of the same person, not as an absolute bar (0.2 still blocked 100% of in-place frames);
    /// Claude checks blur, light and eyes after the photo.
    static let minCaptureQuality: Double = 0.1
    /// Mean luma of the face (0…255) below this: too dark.
    static let darkFaceLuma: Double = 70

    /// Flip the sign of dx if the physical test shows left/right inverted.
    static let mirrorFrontX = false
}

// MARK: - Analyzer

/// Finds the largest face and turns it into a `Position`.
///
/// Physical semantics (B relies on this): instructions refer to moving the PHONE.
/// - dx < 0 → move the phone RIGHT, dx > 0 → move it LEFT
/// - dy < 0 → move the phone UP,    dy > 0 → move it DOWN
/// - distance < 0 → too far (move closer), distance > 0 → too close
///
/// In the mirrored selfie frame, a face right of the zone means the phone is too far
/// left (like a hand mirror), so dx < 0. A face below the zone means the phone is too
/// high, so dy > 0.
nonisolated final class FaceAnalyzer: FrameAnalyzer, @unchecked Sendable {
    private typealias T = FaceTuning

    private let motion: MotionMonitor
    // Reused across frames; only touched on the video queue.
    private let handler = VNSequenceRequestHandler()
    private let facesRequest = VNDetectFaceRectanglesRequest()
    private let qualityRequest = VNDetectFaceCaptureQualityRequest()

    init(motion: MotionMonitor) {
        self.motion = motion
    }

    /// Nothing carried over between frames.
    func reset() {}

    func analyze(_ pixelBuffer: CVPixelBuffer) -> FrameAnalysis {
        let frameSize = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        var result = FrameAnalysis(frameSize: frameSize, tolerance: T.alignedTolerance)

        // Buffers are already upright and mirrored like the preview, so orientation is .up.
        // Vision coordinates: normalized, origin BOTTOM-left.
        guard (try? handler.perform([facesRequest], on: pixelBuffer, orientation: .up)) != nil,
              let face = facesRequest.results?.max(by: { $0.boundingBox.area < $1.boundingBox.area })
        else { return result }

        qualityRequest.inputFaceObservations = [face]
        try? handler.perform([qualityRequest], on: pixelBuffer, orientation: .up)
        let quality = qualityRequest.results?.first?.faceCaptureQuality.map(Double.init) ?? 0

        // Flip Y to get top-left origin, as the user sees the frame; pad to the whole face.
        let box = face.boundingBox
        let faceRect = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        let wholeFace = faceRect.insetBy(dx: -box.width * T.facePadding, dy: -box.height * T.facePadding)

        // Position: the stronger of "centre outside its zone" and "face cut by an edge margin".
        let margin = T.edgeMargin
        let offsetX = Self.stronger(Self.outside(Double(faceRect.midX), T.centerX),
                                    max(0, Double(wholeFace.maxX) - (1 - margin)) - max(0, margin - Double(wholeFace.minX)))
        let offsetY = Self.stronger(Self.outside(Double(faceRect.midY), T.centerY),
                                    max(0, Double(wholeFace.maxY) - (1 - margin)) - max(0, margin - Double(wholeFace.minY)))
        let dx = clampUnit(-offsetX / T.edgeRange) * (T.mirrorFrontX ? -1 : 1)
        let dy = clampUnit(offsetY / T.edgeRange)
        let width = Double(box.width)
        let distance = clampUnit(Self.outside(width, T.minWidth...T.maxWidth) / T.sizeRange)
        let aligned = abs(dx) < T.alignedTolerance && abs(dy) < T.alignedTolerance && abs(distance) < T.alignedTolerance

        // Everything else that keeps the photo from being taken, most important first.
        let yaw = Self.degrees(face.yaw)
        let roll = Self.degrees(face.roll)
        let pitch = Self.degrees(face.pitch)
        let attitude = motion.sample
        let luma = meanLuma(of: pixelBuffer, in: faceRect)
        var blockers: [ReadyBlocker] = []
        if let attitude, attitude.tiltFromUprightDegrees > T.maxTiltFromUprightDegrees { blockers.append(.tilt) }
        if abs(pitch) > T.maxPitchDegrees { blockers.append(.pitch) }
        if abs(yaw) > T.maxYawDegrees { blockers.append(.yaw) }
        if abs(roll) > T.maxRollDegrees { blockers.append(.roll) }
        if luma < T.darkFaceLuma { blockers.append(.dark) }
        if let attitude, attitude.rotationRate > T.maxRotationRate { blockers.append(.shake) }
        if quality < T.minCaptureQuality { blockers.append(.quality) }

        result.position = Position(dx: dx, dy: dy, distance: distance, ready: aligned && blockers.isEmpty)
        result.targetBox = wholeFace
        result.blockers = blockers
        // A tilted phone is the root cause of most framing trouble: say it any time.
        // The rest only once the face is in the zone (otherwise directions come first).
        if blockers.contains(.tilt) {
            result.hint = .holdUpright
        } else if aligned, let first = blockers.first {
            result.hint = switch first {
            case .pitch: pitch * T.pitchSignWhenPhoneLow > 0 ? .raiseToEyeLevel : .lowerToEyeLevel
            case .yaw, .roll: .faceThePhone
            case .dark: .moreLight
            default: .holdStill
            }
        }
        result.details = String(format: "q %.2f yaw %+.0f roll %+.0f pitch %+.0f luma %.0f w %.2f",
                                quality, yaw, roll, pitch, luma, width)
            + (attitude.map { String(format: "\ntilt %.0f° rot %.2f", $0.tiltFromUprightDegrees, $0.rotationRate) } ?? "")
        return result
    }

    /// How far `value` is outside `range` (negative below, positive above, 0 inside).
    private static func outside(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        value < range.lowerBound ? value - range.lowerBound : value > range.upperBound ? value - range.upperBound : 0
    }

    private static func stronger(_ a: Double, _ b: Double) -> Double {
        abs(a) >= abs(b) ? a : b
    }

    private static func degrees(_ radians: NSNumber?) -> Double {
        (radians?.doubleValue ?? 0) * 180 / .pi
    }
}

private extension CGRect {
    nonisolated var area: CGFloat { width * height }
}
