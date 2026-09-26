import CoreGraphics
import CoreVideo
import Vision

// MARK: - Tuning

/// ID card tuning (Italian CIE: ID-1 card, glossy polycarbonate). Coordinates are normalized to
/// the frame as the user sees it (rear camera, not mirrored), origin top-left.
///
/// Like the selfie, no precise spot: dx / dy are 0 while the whole card is inside the frame,
/// distance is 0 while its width is in [minWidth, maxWidth].
nonisolated enum DocumentTuning {
    /// Space kept free on every edge of the frame.
    static let edgeMargin: Double = 0.05
    /// Card width (long side, fraction of the frame width): below = text too small, above = too close.
    static let minWidth: Double = 0.5
    static let maxWidth: Double = 0.85
    /// How far past an edge maps to ±1 on dx / dy.
    static let edgeRange: Double = 0.25
    /// How far outside [minWidth, maxWidth] maps to ±1 on distance.
    static let sizeRange: Double = 0.25
    /// |dx|, |dy|, |distance| must all be below this for `ready`.
    static let alignedTolerance: Double = 0.12
    /// Max relative length difference between opposite sides, averaged over `perspectiveFrames`:
    /// above it the phone isn't parallel to the card. (0.08 blocked 97% of the in-place frames by hand.)
    static let maxPerspective: Double = 0.18
    static let perspectiveFrames = 5
    /// Max centre movement between two frames (frame widths), averaged over `motionFrames`: above it the photo would blur.
    static let maxFrameMotion: Double = 0.022
    static let motionFrames = 3

    /// Glare: luma at or above this (full range 0…255) counts as burnt out…
    static let glareLuma: UInt8 = 250
    /// …and above this fraction of the card area there's no photo.
    static let maxGlareFraction: Double = 0.02
    /// Measure glare on every Nth pixel, in both directions.
    static let glareSampleStep = 4

    /// Look for the side every this many frames (~0.5 s at 15 fps): MRZ = back, portrait = front.
    static let textCheckEveryFrames = 8
    /// MRZ filler: seen on the back of the CIE, never on the front.
    static let mrzMarker = "<<<"

    /// ID-1 card (85.6 × 54 mm): real width and long/short ratio.
    static let cardWidthMM: Double = 85.6
    static let cardAspect: Double = 1.586
    /// Accepted short/long side ratio: 1 / cardAspect ± this (perspective changes it a little).
    static let aspectTolerance: Double = 0.15
    /// Smallest card-shaped quad taken as the card (long side / frame width), so guidance starts early.
    static let detectMinWidth: Double = 0.2
    /// Below this, document segmentation has usually outlined the table, not the card
    /// (0.45 on a card near the edge, 0.99 on a framed one): fall back to rectangles.
    static let minSegmentationConfidence: Float = 0.8
}

// MARK: - Analyzer

/// Finds the ID card and turns it into a `Position`, with the same physical
/// semantics as `FaceAnalyzer` (instructions for moving the PHONE):
/// - dx < 0 → move RIGHT, dx > 0 → LEFT
/// - dy < 0 → towards the top edge of the phone ("forward"), dy > 0 → "back"
/// - distance < 0 → too far ("lower"), distance > 0 → too close ("raise")
///
/// The rear frame isn't mirrored: a card cut by the right edge means the phone
/// must go right, so dx < 0; cut by the bottom edge, the phone must go back, so dy > 0.
///
/// `ready` = whole card inside, right size, phone parallel, steady, no glare, front side.
/// The 500 ms hold before the photo is in `CaptureController`.
nonisolated final class DocumentAnalyzer: FrameAnalyzer, @unchecked Sendable {
    private typealias T = DocumentTuning

    // Reused across frames; only touched on the video queue.
    private let handler = VNSequenceRequestHandler()
    private let segmentationRequest = VNDetectDocumentSegmentationRequest()
    private let rectanglesRequest: VNDetectRectanglesRequest = {
        let request = VNDetectRectanglesRequest()
        // Loose here: the real aspect check is done in pixels in `Card.init`.
        request.minimumAspectRatio = 0.3
        request.maximumAspectRatio = 1
        request.minimumSize = Float(T.detectMinWidth)
        request.minimumConfidence = 0.6
        request.maximumObservations = 4
        return request
    }()
    private let textRequest: VNRecognizeTextRequest = {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        return request
    }()
    /// The portrait printed on the front of the card.
    private let portraitRequest = VNDetectFaceRectanglesRequest()
    private var previousCenter: CGPoint?
    private var recentPerspective: [Double] = []
    private var recentMotion: [Double] = []
    private var framesSinceTextCheck = T.textCheckEveryFrames
    private var side: CardSide?

    func reset() {
        previousCenter = nil
        recentPerspective.removeAll()
        recentMotion.removeAll()
        framesSinceTextCheck = T.textCheckEveryFrames   // check the side as soon as a card shows up
        side = nil
    }

    func analyze(_ pixelBuffer: CVPixelBuffer) -> FrameAnalysis {
        let frameSize = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        var result = FrameAnalysis(frameSize: frameSize, tolerance: T.alignedTolerance)
        guard let card = detectCard(in: pixelBuffer, frameSize: frameSize) else {
            reset()
            return result
        }

        // Movement since the previous frame, in frame widths (unknown on the first frame = moving).
        let motion = previousCenter.map {
            hypot(Double(card.center.x - $0.x), Double(card.center.y - $0.y) * frameSize.height / frameSize.width)
        } ?? 1
        previousCenter = card.center

        // How far the card goes past each edge margin (0 = inside).
        let box = card.boundingBox
        let margin = T.edgeMargin
        let cutLeft = max(0, margin - Double(box.minX))
        let cutRight = max(0, Double(box.maxX) - (1 - margin))
        let cutTop = max(0, margin - Double(box.minY))
        let cutBottom = max(0, Double(box.maxY) - (1 - margin))

        let dx = clampUnit(-(cutRight - cutLeft) / T.edgeRange)
        let dy = clampUnit((cutBottom - cutTop) / T.edgeRange)
        let width = card.widthRatio
        let distance = width < T.minWidth ? clampUnit((width - T.minWidth) / T.sizeRange)
            : width > T.maxWidth ? clampUnit((width - T.maxWidth) / T.sizeRange)
            : 0
        let aligned = abs(dx) < T.alignedTolerance && abs(dy) < T.alignedTolerance && abs(distance) < T.alignedTolerance

        let glare = glareFraction(in: pixelBuffer, quad: card.corners)
        updateSide(in: pixelBuffer, cardBox: box)

        // Averaged over a few frames: one jittery corner shouldn't block the photo.
        let perspective = Self.average(appending: card.perspective, to: &recentPerspective, keeping: T.perspectiveFrames)
        let averageMotion = Self.average(appending: motion, to: &recentMotion, keeping: T.motionFrames)
        let flat = perspective < T.maxPerspective
        let steady = averageMotion < T.maxFrameMotion
        let noGlare = glare <= T.maxGlareFraction

        result.position = Position(dx: dx, dy: dy, distance: distance, ready: aligned && flat && steady && noGlare)
        result.targetQuad = card.corners
        result.targetBox = box
        result.cardSide = side
        result.blockers = [(!noGlare, ReadyBlocker.glare), (!flat, .perspective), (!steady, .motion)]
            .filter(\.0).map(\.1)
        // Only once the card is framed (otherwise directions come first).
        result.hint = !aligned ? nil
            : !noGlare ? .glare
            : !flat ? .holdFlat
            : !steady ? .holdStill
            : nil
        result.details = String(format: "persp %.2f  glare %.3f  motion %.3f  side %@  ",
                                perspective, glare, averageMotion, side?.rawValue ?? "?") + card.source
        return result
    }

    // MARK: - Detection

    /// Document segmentation first; if it finds nothing card-shaped, the largest card-shaped rectangle.
    private func detectCard(in pixelBuffer: CVPixelBuffer, frameSize: CGSize) -> Card? {
        // Buffers are already upright, so orientation is .up.
        if (try? handler.perform([segmentationRequest], on: pixelBuffer, orientation: .up)) != nil,
           let observation = segmentationRequest.results?.first,
           observation.confidence >= T.minSegmentationConfidence,
           let card = Card(observation, frameSize: frameSize, source: "segment") {
            return card
        }
        guard (try? handler.perform([rectanglesRequest], on: pixelBuffer, orientation: .up)) != nil else { return nil }
        return rectanglesRequest.results?
            .compactMap { Card($0, frameSize: frameSize, source: "rect") }
            .max { $0.widthRatio < $1.widthRatio }
    }

    // MARK: - Glare

    /// Fraction of near-white luma samples inside the card (420f: plane 0 is full-range luma, rows top to bottom).
    private func glareFraction(in pixelBuffer: CVPixelBuffer, quad: [CGPoint]) -> Double {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard CVPixelBufferGetPlaneCount(pixelBuffer) > 0,
              let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)
        else { return 0 }
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let corners = quad.map { CGPoint(x: $0.x * CGFloat(width), y: $0.y * CGFloat(height)) }

        let minX = max(0, Int(corners.map(\.x).min() ?? 0)), maxX = min(width - 1, Int(corners.map(\.x).max() ?? 0))
        let minY = max(0, Int(corners.map(\.y).min() ?? 0)), maxY = min(height - 1, Int(corners.map(\.y).max() ?? 0))
        guard minX < maxX, minY < maxY else { return 0 }

        var inside = 0
        var burnt = 0
        for y in stride(from: minY, through: maxY, by: T.glareSampleStep) {
            let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
            for x in stride(from: minX, through: maxX, by: T.glareSampleStep)
            where Self.contains(corners, CGPoint(x: x, y: y)) {
                inside += 1
                if row[x] >= T.glareLuma { burnt += 1 }
            }
        }
        return inside > 0 ? Double(burnt) / Double(inside) : 0
    }

    /// Point inside a convex quadrilateral: same side of all four edges.
    private static func contains(_ quad: [CGPoint], _ point: CGPoint) -> Bool {
        var sign: CGFloat = 0
        for i in 0..<4 {
            let a = quad[i], b = quad[(i + 1) % 4]
            let cross = (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
            if cross != 0 {
                if sign == 0 { sign = cross } else if (cross > 0) != (sign > 0) { return false }
            }
        }
        return true
    }

    private static func average(appending value: Double, to values: inout [Double], keeping count: Int) -> Double {
        values.append(value)
        if values.count > count { values.removeFirst(values.count - count) }
        return values.reduce(0, +) / Double(values.count)
    }

    // MARK: - Side

    /// Every few frames: an MRZ ("<<<") means the back, the printed portrait means the front,
    /// neither means we can't tell yet. The result holds until the next check.
    private func updateSide(in pixelBuffer: CVPixelBuffer, cardBox: CGRect) {
        framesSinceTextCheck += 1
        guard framesSinceTextCheck >= T.textCheckEveryFrames else { return }
        framesSinceTextCheck = 0

        // Vision's region of interest: normalized, origin bottom-left.
        let region = CGRect(x: cardBox.minX, y: 1 - cardBox.maxY, width: cardBox.width, height: cardBox.height)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !region.isNull, region.width > 0, region.height > 0 else { return }
        textRequest.regionOfInterest = region
        portraitRequest.regionOfInterest = region
        guard (try? handler.perform([textRequest, portraitRequest], on: pixelBuffer, orientation: .up)) != nil else { return }
        let text = (textRequest.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        if text.contains(T.mrzMarker) {
            side = .back
        } else if !(portraitRequest.results ?? []).isEmpty {
            side = .front
        } else {
            side = nil
        }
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

        // A whole card can't be wider than the frame: that's the table or the page around it.
        let widthRatio = long / Double(frameSize.width)
        guard abs(short / long - 1 / T.cardAspect) <= T.aspectTolerance,
              widthRatio >= T.detectMinWidth, widthRatio <= 1
        else { return nil }

        self.corners = corners
        self.center = CGPoint(x: corners.map(\.x).reduce(0, +) / 4, y: corners.map(\.y).reduce(0, +) / 4)
        self.widthRatio = widthRatio
        self.perspective = max(abs(top - bottom) / max(top, bottom), abs(left - right) / max(left, right))
        self.source = source
    }
}
