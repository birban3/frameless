import CoreGraphics
import CoreVideo

/// Result of analysing one camera frame.
nonisolated struct FrameAnalysis: Sendable {
    /// nil = no target in frame (no face / no document): guidance stays still.
    var position: Position?
    /// Target box, normalized 0…1, origin top-left, in the frame as the user sees it.
    var targetBox: CGRect?
    /// Pixel size of the analysed (already rotated) frame.
    var frameSize: CGSize
    /// |dx|, |dy|, |distance| below this count as aligned.
    var tolerance: Double
    /// Analyzer-specific values for the debug overlay.
    var details: String = ""
}

/// Turns camera frames into a `Position`. Called on the camera's video queue.
nonisolated protocol FrameAnalyzer: AnyObject, Sendable {
    func analyze(_ pixelBuffer: CVPixelBuffer) -> FrameAnalysis
}

nonisolated func clampUnit(_ value: Double) -> Double {
    min(1, max(-1, value))
}
