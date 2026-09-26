import CoreGraphics
import CoreVideo

/// Result of analysing one camera frame.
nonisolated struct FrameAnalysis: Sendable {
    /// nil = no target in frame (no face / no document): guidance stays still.
    var position: Position?
    /// Target box, normalized 0…1, origin top-left, in the frame as the user sees it.
    var targetBox: CGRect?
    /// Target corners (top-left, top-right, bottom-right, bottom-left), same coordinates. Documents only.
    var targetQuad: [CGPoint]?
    /// Pixel size of the analysed (already rotated) frame.
    var frameSize: CGSize
    /// |dx|, |dy|, |distance| below this count as aligned.
    var tolerance: Double
    /// Something `Position` can't express that blocks `ready`, spoken if it lasts.
    var hint: CaptureHint?
    /// Every condition failing on this frame, most important first ("blocked by" in the overlay).
    var blockers: [ReadyBlocker] = []
    /// ID card: which side the camera sees (nil = can't tell yet).
    var cardSide: CardSide?
    /// Analyzer-specific values for the debug overlay.
    var details: String = ""
}

nonisolated enum CardSide: String, Sendable {
    case front, back
}

/// What blocks the photo besides position, as a phrase. Timings are in `CaptureTuning`.
nonisolated enum CaptureHint: Equatable, Sendable {
    case faceThePhone, raiseToEyeLevel, lowerToEyeLevel, holdUpright, moreLight, holdStill
    case holdFlat, glare, sameSide

    var text: String {
        switch self {
        case .faceThePhone: Spoken.faceThePhone
        case .raiseToEyeLevel: Spoken.raiseToEyeLevel
        case .lowerToEyeLevel: Spoken.lowerToEyeLevel
        case .holdUpright: Spoken.holdUpright
        case .moreLight: Spoken.moreLight
        case .holdStill: Spoken.holdStill
        case .holdFlat: Spoken.holdFlat
        case .glare: Spoken.glare
        case .sameSide: Spoken.sameSide
        }
    }
}

/// A condition that keeps `ready` false although the target is framed.
nonisolated enum ReadyBlocker: String, CaseIterable, Sendable {
    // Selfie
    case tilt, pitch, yaw, roll, dark, shake, quality
    // ID card
    case perspective, motion, glare, sameSide
}

/// Turns camera frames into a `Position`. Called on the camera's video queue.
nonisolated protocol FrameAnalyzer: AnyObject, Sendable {
    func analyze(_ pixelBuffer: CVPixelBuffer) -> FrameAnalysis
    /// Forgets what earlier frames said (new step, or back from a photo check). Video queue too.
    func reset()
}

nonisolated func clampUnit(_ value: Double) -> Double {
    min(1, max(-1, value))
}

/// Mean luma (0…255) inside a normalized top-left rect, on every `step`-th pixel
/// (420f buffers: plane 0 is full-range luma, rows top to bottom).
nonisolated func meanLuma(of pixelBuffer: CVPixelBuffer, in rect: CGRect, step: Int = 6) -> Double {
    CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
    guard CVPixelBufferGetPlaneCount(pixelBuffer) > 0,
          let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)
    else { return 0 }
    let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
    let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
    let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
    let minX = max(0, Int(rect.minX * CGFloat(width))), maxX = min(width - 1, Int(rect.maxX * CGFloat(width)))
    let minY = max(0, Int(rect.minY * CGFloat(height))), maxY = min(height - 1, Int(rect.maxY * CGFloat(height)))
    guard minX < maxX, minY < maxY else { return 0 }

    var sum = 0
    var count = 0
    for y in stride(from: minY, through: maxY, by: step) {
        let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
        for x in stride(from: minX, through: maxX, by: step) {
            sum += Int(row[x])
            count += 1
        }
    }
    return count > 0 ? Double(sum) / Double(count) : 0
}
