import Foundation

/// Hops and timers on the main thread through GCD, never through a Swift `Task`.
///
/// Voice, haptics and camera must not be called from inside a Task: on iOS 26 the voice selection
/// (AXCoreUtilities, used by AVSpeechSynthesizer) logs "unsafeForcedSync called from Swift Concurrent
/// context" and blocks a cooperative thread. A GCD block on the main queue is not a Swift concurrency
/// context, so everything that ends up speaking, vibrating or touching the camera comes back through here.
nonisolated enum MainQueue {
    static func async(_ work: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated(work) }
    }

    static func after(_ seconds: Double, _ work: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated(work) }
    }
}

/// Repeating timer on the main queue (see `MainQueue`). Stops when released.
final class MainTicker {
    private var timer: DispatchSourceTimer?

    var isRunning: Bool { timer != nil }

    /// First tick after `interval`, then every `interval` seconds until `stop()`.
    func start(every interval: Double, _ tick: @escaping @MainActor @Sendable () -> Void) {
        stop()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(5))
        timer.setEventHandler { MainActor.assumeIsolated(tick) }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }
}
