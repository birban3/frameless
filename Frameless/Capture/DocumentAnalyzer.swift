import CoreGraphics
import CoreVideo
import Vision

// MARK: - Tuning

/// ID card tuning. Coordinates are normalized to the frame as the user sees it
/// (rear camera, not mirrored), origin top-left.
nonisolated enum DocumentTuning {
    /// Where the centre of the card should be.
    static let targetCenter = CGPoint(x: 0.5, y: 0.5)
    /// Target card width (its long side) as a fraction of the frame width.
    static let targetWidth: Double = 0.65
    // Same reasoning as FaceTuning: ±5% dead zone in B's voice, ±6% for `ready`.
    /// Centre offset that maps to ±1 on dx / dy.
    static let positionRange: Double = 0.5
    /// Width difference that maps to ±1 on distance.
    static let sizeRange: Double = 0.5
    /// |dx|, |dy|, |distance| must all be below this for `ready`.
    static let alignedTolerance: Double = 0.12
    /// Max relative length difference between opposite sides: above it the phone isn't parallel to the card.
    static let maxPerspective: Double = 0.08
    /// Max centre movement between two frames, in frame widths: above it the photo would blur.
    static let maxFrameMotion: Double = 0.015
    /// ID-1 card (85.6 × 54 mm): real width and long/short ratio.
    static let cardWidthMM: Double = 85.6
    static let cardAspect: Double = 1.586
    /// Accepted short/long side ratio: 1 / cardAspect ± this (perspective changes it a little).
    static let aspectTolerance: Double = 0.15
    /// Smallest card accepted: long side as a fraction of the frame width.
    static let minWidth: Double = 0.2
    /// Spoken when centred and at the right distance but the phone is tilted.
    static let notFlatHint = "Hold the phone flat."
}

// MARK: - Analyzer

/// Finds the ID card and turns it into a `Position`, with the same physical
/// semantics as `FaceAnalyzer` (instructions for moving the PHONE):
/// - dx < 0 → move RIGHT, dx > 0 → LEFT
/// - dy < 0 → move UP (towards the top edge of the phone), dy > 0 → DOWN
/// - distance < 0 → too far, distance > 0 → too close
///
/// The rear frame isn't mirrored: a card right of the target means the phone
/// must go right to be above it, so dx = -(x offset); a card below the target
/// means the phone must go towards its bottom edge, so dy = +(y offset).
///
/// `ready` = centred, right size, phone parallel to the card, not moving.
/// The 500 ms hold before the photo is in `CaptureController`.
nonisolated final class DocumentAnalyzer: FrameAnalyzer, @unchecked Sendable {
    private typealias T = DocumentTuning

    // Reused across frames; only touched on the video queue.
    private let handler = VNSequenceRequestHandler()
    private let segmentationRequest = VNDetectDocumentSegmentationRequest()
    private let rectanglesRequest: VNDetectRectanglesRequest = {
        let request = VNDetectRectanglesRequest()
        // Loose here: the real aspect check is done in pixels in `card(from:)`.
        request.minimumAspectRatio = 0.3
        request.maximumAspectRatio = 1
        request.minimumSize = Float(T.minWidth)
        request.minimumConfidence = 0.6
        request.maximumObservations = 4
        return request
    }()
    private var previousCenter: CGPoint?

    func analyze(_ pixelBuffer: CVPixelBuffer) -> FrameAnalysis {
        let frameSize = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        var result = FrameAnalysis(frameSize: frameSize, tolerance: T.alignedTolerance)
        guard let card = detectCard(in: pixelBuffer, frameSize: frameSize) else {
            previousCenter = nil
            return result
        }

        // Movement since the previous frame, in frame widths (unknown on the first frame = moving).
        let motion = previousCenter.map {
            hypot(Double(card.center.x - $0.x), Double(card.center.y - $0.y) * frameSize.height / frameSize.width)
        } ?? 1
        previousCenter = card.center

        let offsetX = Double(card.center.x - T.targetCenter.x)
        let offsetY = Double(card.center.y - T.targetCenter.y)
        let dx = clampUnit(-offsetX / T.positionRange)
        let dy = clampUnit(offsetY / T.positionRange)
        let distance = clampUnit((card.widthRatio - T.targetWidth) / T.sizeRange)
        let aligned = abs(dx) < T.alignedTolerance && abs(dy) < T.alignedTolerance && abs(distance) < T.alignedTolerance
        let flat = card.perspective < T.maxPerspective
        let steady = motion < T.maxFrameMotion

        result.position = Position(dx: dx, dy: dy, distance: distance, ready: aligned && flat && steady)
        result.targetQuad = card.corners
        result.targetBox = card.boundingBox
        result.hint = aligned && !flat ? T.notFlatHint : nil
        result.details = String(format: "persp %.2f  motion %.3f  ", card.perspective, motion) + card.source
        return result
    }

    // MARK: - Detection

    /// Document segmentation first; if it finds nothing card-shaped, the largest card-shaped rectangle.
    private func detectCard(in pixelBuffer: CVPixelBuffer, frameSize: CGSize) -> Card? {
        // Buffers are already upright, so orientation is .up.
        if (try? handler.perform([segmentationRequest], on: pixelBuffer, orientation: .up)) != nil,
           let observation = segmentationRequest.results?.first,
           let card = Card(observation, frameSize: frameSize, source: "segment") {
            return card
        }
        guard (try? handler.perform([rectanglesRequest], on: pixelBuffer, orientation: .up)) != nil else { return nil }
        return rectanglesRequest.results?
            .compactMap { Card($0, frameSize: frameSize, source: "rect") }
            .max { $0.widthRatio < $1.widthRatio }
    }
}

/// A card-shaped quadrilateral. Built only if its proportions and size look like an ID-1 card.
private nonisolated struct Card {
    /// Corners, normalized, origin top-left: top-left, top-right, bottom-right, bottom-left.
    let corners: [CGPoint]
    let center: CGPoint
    /// Long side / frame width, in pixels.
    let widthRatio: Double
    /// Relative length difference between opposite sides (0 = seen straight from above).
    let perspective: Double
    let source: String

    var boundingBox: CGRect {
        let xs = corners.map(\.x), ys = corners.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    init?(_ observation: VNRectangleObservation, frameSize: CGSize, source: String) {
        typealias T = DocumentTuning
        // Vision: origin bottom-left → flip Y.
        let corners = [observation.topLeft, observation.topRight, observation.bottomRight, observation.bottomLeft]
            .map { CGPoint(x: $0.x, y: 1 - $0.y) }
        let pixels = corners.map { CGPoint(x: $0.x * frameSize.width, y: $0.y * frameSize.height) }
        func side(_ a: Int, _ b: Int) -> Double {
            Double(hypot(pixels[a].x - pixels[b].x, pixels[a].y - pixels[b].y))
        }
        let top = side(0, 1), right = side(1, 2), bottom = side(2, 3), left = side(3, 0)
        let horizontal = (top + bottom) / 2
        let vertical = (left + right) / 2
        let long = max(horizontal, vertical)
        let short = min(horizontal, vertical)
        guard long > 0, top > 0, bottom > 0, left > 0, right > 0 else { return nil }

        let widthRatio = long / Double(frameSize.width)
        guard abs(short / long - 1 / T.cardAspect) <= T.aspectTolerance, widthRatio >= T.minWidth else { return nil }

        self.corners = corners
        self.center = CGPoint(x: corners.map(\.x).reduce(0, +) / 4, y: corners.map(\.y).reduce(0, +) / 4)
        self.widthRatio = widthRatio
        self.perspective = max(abs(top - bottom) / max(top, bottom), abs(left - right) / max(left, right))
        self.source = source
    }
}
