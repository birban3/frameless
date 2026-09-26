import Foundation

/// Provisional `GuidanceOutput` that prints to the console, so the app runs
/// without B's `GuidanceEngine`. Swap it out in `ContentView`.
final class LoggingGuidance: GuidanceOutput {
    /// `update` arrives at up to 15 Hz: log at most this often.
    private let updateLogInterval: TimeInterval = 0.5
    private var lastUpdateLog = Date.distantPast

    func update(_ position: Position) {
        let now = Date()
        guard now.timeIntervalSince(lastUpdateLog) >= updateLogInterval else { return }
        lastUpdateLog = now
        print(String(format: "[Guidance] update dx %+.2f  dy %+.2f  distance %+.2f  ready %@",
                     position.dx, position.dy, position.distance, position.ready ? "yes" : "no"))
    }

    func lockOn() {
        print("[Guidance] lockOn")
    }

    func speak(_ text: String) {
        print("[Guidance] speak: \(text)")
    }

    func stop() {
        print("[Guidance] stop")
    }
}
