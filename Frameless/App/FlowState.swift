import Observation
import UIKit

/// Steps of the identity check, in order.
enum FlowState {
    case intro, selfie, document, done

    /// Short, non-visual phrase spoken when the step starts.
    var announcement: String? {
        switch self {
        case .intro: nil
        case .selfie: Spoken.selfieIntro
        // "Photo accepted." (or the verdict) is said by CaptureController right before.
        case .document: [Spoken.selfieDone, Spoken.documentIntro].joined(separator: " ")
        case .done: Spoken.finished
        }
    }
}

/// Holds the current step and the photos taken so far.
@Observable
final class FlowController {
    private(set) var state: FlowState = .intro
    private(set) var selfieImage: UIImage?
    private(set) var documentImage: UIImage?
    /// Last check of each photo (offline = decided by the local rules).
    private(set) var selfieCheck: CheckResult?
    private(set) var documentCheck: CheckResult?

    func start() {
        clearPhotos()
        state = .selfie
    }

    func restart() {
        clearPhotos()
        state = .intro
    }

    /// Stores a checked photo (accepted, or kept after the last retake) and moves to the next step.
    func didCapture(_ image: UIImage, mode: CaptureMode, check: CheckResult) {
        switch mode {
        case .selfie:
            selfieImage = image
            selfieCheck = check
        case .document:
            documentImage = image
            documentCheck = check
        }
        state = mode == .selfie ? .document : .done
    }

    private func clearPhotos() {
        selfieImage = nil
        documentImage = nil
        selfieCheck = nil
        documentCheck = nil
    }
}
