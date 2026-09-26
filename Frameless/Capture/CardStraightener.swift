import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit
import Vision

/// Straightened ID card image, for the final screen and the MRZ.
nonisolated enum CardStraightenerTuning {
    /// Long side of the output, pixels (the video frame gives ~1000 across the card anyway).
    static let maxWidth: CGFloat = 1600
    /// Text that marks the MRZ (only on the back): it must end up in the bottom half.
    static let mrzMarker = "<<"
}

/// Cuts the card out of the photo along the detected quad, flattens it (CIPerspectiveCorrection),
/// turns it landscape at the ID-1 ratio (1.586) and picks 0° or 180° by reading the text:
/// on the back the MRZ must be at the bottom; otherwise the lines must run left to right.
/// (Vision's accurate OCR reads upside-down text too, with the same confidence: the amount of text
/// read can't tell the two apart, the direction of the lines can.)
/// The photo check still gets the whole frame.
nonisolated enum CardStraightener {
    private typealias T = CardStraightenerTuning
    private static let context = CIContext()

    /// `quad`: card corners, normalized, origin top-left, any order. nil = no quad or it couldn't be done.
    @concurrent
    static func straighten(_ image: UIImage, quad: [CGPoint]?) async -> UIImage? {
        guard let quad, quad.count == 4, let cgImage = image.cgImage else { return nil }
        let started = ProcessInfo.processInfo.systemUptime
        let size = CGSize(width: cgImage.width, height: cgImage.height)

        // Flatten: corners in Core Image coordinates (pixels, origin bottom-left).
        let corners = clockwise(quad).map { CGPoint(x: $0.x * size.width, y: (1 - $0.y) * size.height) }
        let filter = CIFilter.perspectiveCorrection()
        filter.inputImage = CIImage(cgImage: cgImage)
        filter.topLeft = corners[0]
        filter.topRight = corners[1]
        filter.bottomRight = corners[2]
        filter.bottomLeft = corners[3]
        guard var card = filter.outputImage.map(atOrigin), card.extent.width > 1, card.extent.height > 1 else { return nil }

        // Landscape, then exactly the card's proportions.
        if card.extent.height > card.extent.width { card = atOrigin(card.oriented(.right)) }
        let width = min(T.maxWidth, card.extent.width.rounded())
        let height = (width / DocumentTuning.cardAspect).rounded()
        card = card.transformed(by: CGAffineTransform(scaleX: width / card.extent.width, y: height / card.extent.height))
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        guard let landscape = context.createCGImage(card, from: frame) else { return nil }

        // Upright or upside down.
        let reading = read(landscape)
        let flip = reading.mrzRank != 0 ? reading.mrzRank < 0 : reading.direction < 0
        let result = flip ? context.createCGImage(CIImage(cgImage: landscape).oriented(.down), from: frame) : landscape
        // Counts and scores only: never the text itself.
        print("[Card] straightened \(Int(width))x\(Int(height)) in \(String(format: "%.2f", ProcessInfo.processInfo.systemUptime - started)) s,"
              + " turned 180°: \(flip) (lines \(reading.lines), direction \(Int(reading.direction)), mrz \(reading.mrzRank))")
        return result.map { UIImage(cgImage: $0) }
    }

    // MARK: - Pieces

    /// Which way the text on the card reads.
    private struct Reading {
        var lines = 0
        /// Σ characters × confidence × (+1 line reads left to right, -1 right to left = upside down).
        var direction = 0.0
        /// 1 = MRZ in the bottom half, -1 = MRZ in the top half (upside down), 0 = no MRZ read.
        var mrzRank = 0
    }

    private static func read(_ image: CGImage) -> Reading {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        var reading = Reading()
        var mrzMidY: [CGFloat] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            reading.lines += 1
            // Corners come in reading order: an upside-down line has its "top right" left of its "top left".
            let sign: Double = observation.topRight.x >= observation.topLeft.x ? 1 : -1
            reading.direction += sign * Double(candidate.confidence) * Double(candidate.string.count)
            // Vision: normalized, origin bottom-left.
            if candidate.string.contains(T.mrzMarker) { mrzMidY.append(observation.boundingBox.midY) }
        }
        if !mrzMidY.isEmpty { reading.mrzRank = mrzMidY.reduce(0, +) / CGFloat(mrzMidY.count) < 0.5 ? 1 : -1 }
        return reading
    }

    /// Corners as top-left, top-right, bottom-right, bottom-left (top-left origin, y down):
    /// clockwise from the one nearest the frame's top-left, so the output is never mirrored.
    private static func clockwise(_ points: [CGPoint]) -> [CGPoint] {
        let center = CGPoint(x: points.map(\.x).reduce(0, +) / 4, y: points.map(\.y).reduce(0, +) / 4)
        // y points down, so increasing angle goes clockwise on screen.
        let sorted = points.sorted { atan2($0.y - center.y, $0.x - center.x) < atan2($1.y - center.y, $1.x - center.x) }
        let first = sorted.indices.min { sorted[$0].x + sorted[$0].y < sorted[$1].x + sorted[$1].y } ?? 0
        return (0..<4).map { sorted[(first + $0) % 4] }
    }

    private static func atOrigin(_ image: CIImage) -> CIImage {
        image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
    }
}
