import CoreGraphics
import CoreVideo
import Vision

// MARK: - Tuning

/// Selfie tuning. Coordinates are normalized to the frame as the user sees it
/// (front camera, mirrored), origin top-left.
///
/// The selfie needs the whole face inside the photo and big enough to read, not a precise spot:
/// dx / dy / distance are exactly 0 anywhere inside that zone and grow only when the face is cut
/// by an edge, too small or too big. (B's voice moves to the next axis only inside its 0.1 dead
/// zone, so a zone instead of a point also lets it get past "closer / farther".)
nonisolated enum FaceTuning {
    /// Space kept free on every edge of the frame.
    static let edgeMargin: Double = 0.05
    /// Vision's box stops at the eyebrows and is tight on the sides: grow it by this fraction of
    /// its size on every side, so forehead, chin and ears count as "the whole face".
    static let facePadding: Double = 0.25
    /// Face width (Vision box, fraction of the frame width): below = too small to read, above = too close.
    static let minWidth: Double = 0.25
    static let maxWidth: Double = 0.6
    /// How far past an edge maps to ±1 on dx / dy.
    static let edgeRange: Double = 0.25
    /// How far outside [minWidth, maxWidth] maps to ±1 on distance.
    static let sizeRange: Double = 0.25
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
/// In the mirrored selfie frame, a face cut by the right edge means the phone is
/// too far left (like a hand mirror), so dx < 0. A face cut by the bottom edge
/// means the phone is too high, so dy > 0.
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

        // Flip Y to get top-left origin, as the user sees the frame, then pad to the whole face.
        let box = face.boundingBox
        let wholeFace = CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
            .insetBy(dx: -box.width * T.facePadding, dy: -box.height * T.facePadding)

        // How far the whole face goes past each edge margin (0 = inside).
        let margin = T.edgeMargin
        let cutLeft = max(0, margin - Double(wholeFace.minX))
        let cutRight = max(0, Double(wholeFace.maxX) - (1 - margin))
        let cutTop = max(0, margin - Double(wholeFace.minY))
        let cutBottom = max(0, Double(wholeFace.maxY) - (1 - margin))

        let dx = clampUnit(-(cutRight - cutLeft) / T.edgeRange) * (T.mirrorFrontX ? -1 : 1)
        let dy = clampUnit((cutBottom - cutTop) / T.edgeRange)
        let width = Double(box.width)
        let distance = width < T.minWidth ? clampUnit((width - T.minWidth) / T.sizeRange)
            : width > T.maxWidth ? clampUnit((width - T.maxWidth) / T.sizeRange)
            : 0
        let aligned = abs(dx) < T.alignedTolerance && abs(dy) < T.alignedTolerance && abs(distance) < T.alignedTolerance
        let facing = abs(yaw) < T.maxYawDegrees

        result.position = Position(dx: dx, dy: dy, distance: distance,
                                   ready: aligned && facing && quality >= T.minCaptureQuality)
        result.targetBox = wholeFace
        result.hint = aligned && !facing ? T.notFacingHint : nil
        result.details = String(format: "quality %.2f  yaw %+.0f°  width %.2f", quality, yaw, width)
        return result
    }
}

private extension CGRect {
    nonisolated var area: CGFloat { width * height }
}
