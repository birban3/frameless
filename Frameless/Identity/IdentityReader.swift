import Foundation
import UIKit

/// Reads the holder's details: the MRZ on the back first (checked with its four check digits),
/// Claude on both photos if a check fails, a partly checked MRZ as the last resort.
nonisolated enum IdentityReader {
    /// A partly checked MRZ is still offered for confirmation if at least this many check digits match.
    static let minChecksForUnverified = 2

    /// `back`/`front`: straightened card images (either may be wrong about its side: both are tried).
    @concurrent
    static func read(front: UIImage?, back: UIImage?, checker: QualityChecker) async -> IdentityData? {
        let started = Date()
        var partial: MRZ.Parsed?
        for image in [back, front].compactMap({ $0 }) {
            guard let parsed = MRZReader.read(image) else { continue }
            if parsed.allChecksPassed {
                log("MRZ, 4/4 check digits", started)
                return parsed.data
            }
            if parsed.checksPassed > (partial?.checksPassed ?? -1) { partial = parsed }
        }
        log("MRZ \(partial.map { "\($0.checksPassed)/4 check digits" } ?? "not found"), asking Claude", started)
        if let data = await checker.readCard(front: front, back: back) {
            return data
        }
        if let partial, partial.checksPassed >= minChecksForUnverified, partial.data.isUsable {
            log("using the MRZ with \(partial.checksPassed)/4 check digits", started)
            return partial.data
        }
        log("details not read", started)
        return nil
    }

    /// Never the details themselves.
    private static func log(_ what: String, _ started: Date) {
        print(String(format: "[Identity] %@ (%.1f s)", what, Date().timeIntervalSince(started)))
    }
}
