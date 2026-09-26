import CoreGraphics
import CoreVideo
import Vision

// MARK: - Tuning

/// Selfie tuning. Coordinates are normalized to the frame as the user sees it
/// (front camera, mirrored), origin top-left.
nonisolated enum FaceTuning {
    /// Where the centre of the face should be.
    static let targetCenter = CGPoint(x: 0.5, y: 0.45)
    /// Target face width, as a fraction of the frame width.
    static let targetWidth: Double = 0.45
    // B's voice gives one axis at a time (distance → left/right → up/down) and moves on only when
    // the current axis is inside its dead zone (GuidanceTuning.deadZone = 0.1). With range 0.3 that
    // zone was ±3% of the frame, unreachable by hand: the voice only ever said closer/farther.
    // With 0.5 it's ±5% of the frame; `ready` (tolerance 0.12) becomes ±6%.
    /// Centre offset that maps to ±1 on dx / dy.
    static let positionRange: Double = 0.5
    /// Width difference that maps to ±1 on distance.
    static let sizeRange: Double = 0.5
    /// |dx|, |dy|, |distance| must all be below this for `ready`.
    static let alignedTolerance: Double = 0.12
    /// Max head turn left/right, in degrees, for `ready`.
    static let maxYawDegrees: Double = 15
    /// Min `faceCaptureQuality` (0…1) for `ready`.
    static let minCaptureQuality: Double = 0.3
    /// Flip the sign of dx if the physical test shows left/right inverted.
    static let mirrorFrontX = false
    /// Spoken when the face is framed but turned away from the phone.
    static let notFacingHint = "Turn your face to the phone."
}

// MARK: - Analyzer

/// Finds the largest face and turns it into a `Position`.
///
/// Physical semantics (B relies on this): instructions refer to moving the PHONE.
/// - dx < 0 → move the phone RIGHT, dx > 0 → move it LEFT
/// - dy < 0 → move the phone UP,    dy > 0 → move it DOWN
/// - distance < 0 → too far (move closer), distance > 0 → too close
///
/// In the mirrored selfie frame, a face to the right of the target means the
/// phone is too far left (like a hand mirror), so dx = -(x offset).
/// A face below the target means the phone is too high, so dy = +(y offset).
nonisolated final class FaceAnalyzer: FrameAnalyzer, @unchecked Sendable {
    private typealias T = FaceTuning

    // Reused across frames; only touched on the video queue.
    private let handler = VNSequenceRequestHandler()
    private let facesRequest = VNDetectFaceRectanglesRequest()
    private let qualityRequest = VNDetectFaceCaptureQualityRequest()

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
        let yaw = face.yaw.map { $0.doubleValue * 180 / .pi } ?? 0

        // Flip Y to get top-left origin, as the user sees the frame.
        let box = face.boundingBox
        let topLeftBox = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        let offsetX = Double(topLeftBox.midX - T.targetCenter.x)
        let offsetY = Double(topLeftBox.midY - T.targetCenter.y)

        let dx = clampUnit(-offsetX / T.positionRange) * (T.mirrorFrontX ? -1 : 1)
        let dy = clampUnit(offsetY / T.positionRange)
        let distance = clampUnit((Double(box.width) - T.targetWidth) / T.sizeRange)
        let aligned = abs(dx) < T.alignedTolerance && abs(dy) < T.alignedTolerance && abs(distance) < T.alignedTolerance
        let facing = abs(yaw) < T.maxYawDegrees

        result.position = Position(dx: dx, dy: dy, distance: distance,
                                   ready: aligned && facing && quality >= T.minCaptureQuality)
        result.targetBox = topLeftBox
        result.hint = aligned && !facing ? T.notFacingHint : nil
        result.details = String(format: "quality %.2f  yaw %+.0f°", quality, yaw)
        return result
    }
}

private extension CGRect {
    nonisolated var area: CGFloat { width * height }
}
