import SwiftUI

nonisolated enum DebugSettings {
    /// @AppStorage key for the capture debug overlay.
    static let overlayKey = "debug.captureOverlay"
}

/// Target outline drawn over the camera preview: face box or card corners.
/// Must share the preview's frame (both full screen, aspect-fill).
struct CaptureDebugBox: View {
    let capture: CaptureController

    var body: some View {
        GeometryReader { geometry in
            if let analysis = capture.lastAnalysis {
                let color = analysis.position?.ready == true ? Color.green : Color.yellow
                if let quad = analysis.targetQuad, quad.count == 4 {
                    Path { path in
                        path.addLines(quad.map { Self.aspectFillPoint($0, frame: analysis.frameSize, in: geometry.size) })
                        path.closeSubpath()
                    }
                    .stroke(color, lineWidth: 3)
                } else if let box = analysis.targetBox {
                    let topLeft = Self.aspectFillPoint(CGPoint(x: box.minX, y: box.minY), frame: analysis.frameSize, in: geometry.size)
                    let bottomRight = Self.aspectFillPoint(CGPoint(x: box.maxX, y: box.maxY), frame: analysis.frameSize, in: geometry.size)
                    Rectangle()
                        .stroke(color, lineWidth: 3)
                        .frame(width: bottomRight.x - topLeft.x, height: bottomRight.y - topLeft.y)
                        .position(x: (topLeft.x + bottomRight.x) / 2, y: (topLeft.y + bottomRight.y) / 2)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Maps a normalized top-left point in the frame to view points, for `.resizeAspectFill`.
    static func aspectFillPoint(_ point: CGPoint, frame: CGSize, in view: CGSize) -> CGPoint {
        guard frame.width > 0, frame.height > 0 else { return .zero }
        let scale = max(view.width / frame.width, view.height / frame.height)
        let width = frame.width * scale
        let height = frame.height * scale
        return CGPoint(x: (view.width - width) / 2 + point.x * width,
                       y: (view.height - height) / 2 + point.y * height)
    }
}

/// Numbers for the physical test: move the phone as "move:" says and check they go to zero.
struct CaptureDebugPanel: View {
    let capture: CaptureController

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let analysis = capture.lastAnalysis {
                if let position = analysis.position {
                    Text(String(format: "dx %+.2f   dy %+.2f   dist %+.2f", position.dx, position.dy, position.distance))
                    Text("\(analysis.details)   \(String(format: "%.1f", capture.fps)) fps")
                    Text("ready: \(position.ready ? "YES" : "no")")
                        .foregroundStyle(position.ready ? .green : .white)
                    Text("move: \(Self.moveHint(position, tolerance: analysis.tolerance, hint: analysis.hint, mode: capture.mode ?? .selfie))")
                        .bold()
                    if !position.ready, !analysis.blockers.isEmpty {
                        Text("blocked by: \(analysis.blockers.map(\.rawValue).joined(separator: ", "))")
                            .foregroundStyle(.orange)
                    }
                } else {
                    Text("no target   \(String(format: "%.1f", capture.fps)) fps")
                }
            } else {
                Text("waiting for frames… (\(String(describing: capture.status)))")
            }
            if capture.isWaitingForTurnOver {
                Text("waiting: card to be turned over").foregroundStyle(.yellow)
            }
            if capture.isHoldingForVoice && !capture.isChecking {
                Text("waiting: voice (no guidance while it talks)").foregroundStyle(.yellow)
            }
            if capture.isChecking {
                Text("checking the photo… (try \(capture.attempts))").foregroundStyle(.yellow)
            } else if !capture.lastVerdict.isEmpty {
                Text("last check: \(capture.lastVerdict)")
            }
            if !capture.blockerSummary.isEmpty {
                Text("step: \(capture.blockerSummary) (\(capture.blockedFrames) frames)")
            }
            Button(ScreenText.captureNow) { capture.captureNow() }
                .buttonStyle(.bordered)
                .tint(.white)
        }
        .font(.system(.footnote, design: .monospaced))
        .foregroundStyle(.white)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }

    /// Same semantics as `Position` and the same words as the voice, largest first.
    static func moveHint(_ position: Position, tolerance: Double, hint: CaptureHint?, mode: CaptureMode) -> String {
        var moves: [(amount: Double, phrase: Phrase)] = []
        if abs(position.dx) >= tolerance { moves.append((abs(position.dx), position.dx < 0 ? .moveRight : .moveLeft)) }
        if abs(position.dy) >= tolerance { moves.append((abs(position.dy), position.dy < 0 ? .moveUp : .moveDown)) }
        if abs(position.distance) >= tolerance { moves.append((abs(position.distance), position.distance < 0 ? .closer : .farther)) }
        if moves.isEmpty {
            return position.ready ? Phrase.holdStill.text(for: mode) : (hint?.text ?? "aligned, waiting (quality/steady)")
        }
        return moves.sorted { $0.amount > $1.amount }.map { $0.phrase.text(for: mode) }.joined(separator: " ")
    }
}
