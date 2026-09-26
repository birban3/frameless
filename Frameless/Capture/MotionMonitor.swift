import CoreMotion
import os

/// Latest phone attitude from CoreMotion, readable from any thread (the analyzers run on the video queue).
nonisolated final class MotionMonitor: @unchecked Sendable {
    nonisolated struct Sample: Sendable {
        /// Angle between the phone's long axis and vertical, in degrees (0 = upright, portrait).
        var tiltFromUprightDegrees: Double
        /// Rotation speed, rad/s: hand shake.
        var rotationRate: Double
    }

    /// Updates per second.
    static let rate: Double = 30

    private let manager = CMMotionManager()
    private let queue = OperationQueue()
    private let latest = OSAllocatedUnfairLock<Sample?>(initialState: nil)

    /// nil when not running or not available (Simulator): checks based on it are skipped.
    var sample: Sample? { latest.withLock { $0 } }

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1 / Self.rate
        manager.startDeviceMotionUpdates(to: queue) { [latest] motion, _ in
            guard let motion else { return }
            let g = motion.gravity
            let length = max(1e-6, (g.x * g.x + g.y * g.y + g.z * g.z).squareRoot())
            // Upright portrait: gravity points down the phone's -y axis.
            let tilt = acos(min(1, max(-1, -g.y / length))) * 180 / .pi
            let r = motion.rotationRate
            let rotation = (r.x * r.x + r.y * r.y + r.z * r.z).squareRoot()
            latest.withLock { $0 = Sample(tiltFromUprightDegrees: tilt, rotationRate: rotation) }
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        latest.withLock { $0 = nil }
    }
}
