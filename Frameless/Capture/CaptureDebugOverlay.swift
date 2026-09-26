import SwiftUI

nonisolated enum DebugSettings {
    /// @AppStorage key for the capture debug overlay.
    static let overlayKey = "debug.captureOverlay"
}

/// Target box drawn over the camera preview. Must share the preview's frame
/// (both full screen, aspect-fill).
struct CaptureDebugBox: View {
    let capture: CaptureController

    var body: some View {
        GeometryReader { geometry in
            if let analysis = capture.lastAnalysis, let box = analysis.targetBox {
                let rect = Self.aspectFillRect(box, frame: analysis.frameSize, in: geometry.size)
                Rectangle()
                    .stroke(analysis.position?.ready == true ? Color.green : Color.yellow, lineWidth: 3)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Maps a normalized top-left rect in the frame to view points, for `.resizeAspectFill`.
    static func aspectFillRect(_ rect: CGRect, frame: CGSize, in view: CGSize) -> CGRect {
        guard frame.width > 0, frame.height > 0 else { return .zero }
        let scale = max(view.width / frame.width, view.height / frame.height)
        let width = frame.width * scale
        let height = frame.height * scale
        let originX = (view.width - width) / 2
        let originY = (view.height - height) / 2
        return CGRect(x: originX + rect.minX * width, y: originY + rect.minY * height,
                      width: rect.width * width, height: rect.height * height)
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
                    Text("move: \(Self.moveHint(position, tolerance: analysis.tolerance))")
                        .bold()
                } else {
                    Text("no target   \(String(format: "%.1f", capture.fps)) fps")
                }
            } else {
                Text(capture.mode == .document ? "document analysis: Milestone 3" : "waiting for frames… (\(String(describing: capture.status)))")
            }
            Button("Capture now") { capture.captureNow() }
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

    /// Same semantics as `Position`: instructions for moving the PHONE, largest first.
    static func moveHint(_ position: Position, tolerance: Double) -> String {
        var moves: [(amount: Double, word: String)] = []
        if abs(position.dx) >= tolerance { moves.append((abs(position.dx), position.dx < 0 ? "right" : "left")) }
        if abs(position.dy) >= tolerance { moves.append((abs(position.dy), position.dy < 0 ? "up" : "down")) }
        if abs(position.distance) >= tolerance { moves.append((abs(position.distance), position.distance < 0 ? "closer" : "farther")) }
        if moves.isEmpty { return position.ready ? "hold still" : "aligned, waiting (yaw/quality)" }
        return moves.sorted { $0.amount > $1.amount }.map(\.word).joined(separator: ", ")
    }
}
