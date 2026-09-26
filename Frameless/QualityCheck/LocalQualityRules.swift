import CoreGraphics
import UIKit

/// Offline fallback thresholds (grayscale, longest side `analysisSide` px).
nonisolated enum LocalQualityTuning {
    static let analysisSide = 512
    /// Variance of the Laplacian below this: blurred.
    static let minSharpness: Double = 40
    /// Mean brightness (0…255) outside this range: too dark / too bright.
    static let minBrightness: Double = 60
    static let maxBrightness: Double = 215
    /// ID card: share of burnt-out pixels (≥ glareLuma) in the centre of the photo, where the card is.
    static let glareLuma: UInt8 = 250
    static let maxGlareFraction: Double = 0.02
    static let cardRegion = CGRect(x: 0.15, y: 0.25, width: 0.7, height: 0.5)
}

/// What can be judged without Claude: blur, brightness, glare.
nonisolated enum LocalQualityRules {
    static func verdict(for image: UIImage, mode: CaptureMode) -> QualityVerdict {
        typealias T = LocalQualityTuning
        var details = QualityVerdict.Details()
        guard let gray = Grayscale(image, maxSide: T.analysisSide) else {
            return QualityVerdict(ok: true, problem: nil, action: Spoken.photoClear, details: details)
        }
        let brightness = gray.mean()
        let sharpness = gray.laplacianVariance()
        let glare = mode == .document ? gray.burntFraction(in: T.cardRegion, threshold: T.glareLuma) : 0
        details.blur = sharpness < T.minSharpness
        if mode == .document { details.glareOnText = glare > T.maxGlareFraction }
        print(String(format: "[Quality] local rules: brightness %.0f sharpness %.0f glare %.3f", brightness, sharpness, glare))

        let (problem, action): (String?, String) =
            if brightness < T.minBrightness { ("too_dark", Spoken.tooDark) }
            else if brightness > T.maxBrightness { ("too_bright", Spoken.tooBright) }
            else if sharpness < T.minSharpness { ("blurry", Spoken.blurry) }
            else if glare > T.maxGlareFraction { ("glare", Spoken.glare) }
            else { (nil, Spoken.photoClear) }
        return QualityVerdict(ok: problem == nil, problem: problem, action: action, details: details)
    }
}

/// 8-bit grayscale copy of an image, for the local rules.
private nonisolated struct Grayscale {
    let width: Int
    let height: Int
    let pixels: [UInt8]

    init?(_ image: UIImage, maxSide: Int) {
        guard let cgImage = image.cgImage else { return nil }
        let scale = min(1, Double(maxSide) / Double(max(cgImage.width, cgImage.height)))
        let w = max(1, Int(Double(cgImage.width) * scale))
        let h = max(1, Int(Double(cgImage.height) * scale))
        var buffer = [UInt8](repeating: 0, count: w * h)
        let drawn = buffer.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                          bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        width = w
        height = h
        pixels = buffer
    }

    func mean() -> Double {
        Double(pixels.reduce(0) { $0 + Int($1) }) / Double(max(1, pixels.count))
    }

    /// Variance of the 4-neighbour Laplacian: low = few sharp edges = blurred.
    func laplacianVariance() -> Double {
        guard width > 2, height > 2 else { return 0 }
        var sum = 0.0, sumSquares = 0.0, count = 0.0
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let i = y * width + x
                let value = 4 * Double(pixels[i]) - Double(pixels[i - 1]) - Double(pixels[i + 1])
                    - Double(pixels[i - width]) - Double(pixels[i + width])
                sum += value
                sumSquares += value * value
                count += 1
            }
        }
        let mean = sum / count
        return sumSquares / count - mean * mean
    }

    /// Share of pixels at or above `threshold` inside a normalized top-left rect.
    func burntFraction(in rect: CGRect, threshold: UInt8) -> Double {
        let minX = Int(rect.minX * CGFloat(width)), maxX = Int(rect.maxX * CGFloat(width))
        let minY = Int(rect.minY * CGFloat(height)), maxY = Int(rect.maxY * CGFloat(height))
        var burnt = 0, total = 0
        for y in max(0, minY)..<min(height, maxY) {
            for x in max(0, minX)..<min(width, maxX) {
                total += 1
                if pixels[y * width + x] >= threshold { burnt += 1 }
            }
        }
        return total > 0 ? Double(burnt) / Double(total) : 0
    }
}
