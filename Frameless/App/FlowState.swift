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
        case .document: [Spoken.photoAccepted, Spoken.selfieDone, Spoken.documentIntro].joined(separator: " ")
        case .done: [Spoken.photoAccepted, Spoken.finished].joined(separator: " ")
        }
    }
}

/// Holds the current step and the photos taken so far.
@Observable
final class FlowController {
    private(set) var state: FlowState = .intro
    private(set) var selfieImage: UIImage?
    private(set) var documentImage: UIImage?

    func start() {
        clearPhotos()
        state = .selfie
    }

    func restart() {
        clearPhotos()
        state = .intro
    }

    /// Stores a captured photo and moves to the next step.
    func didCapture(_ image: UIImage, mode: CaptureMode) {
        switch mode {
        case .selfie: selfieImage = image
        case .document: documentImage = image
        }
        onCaptured(image: image, mode: mode)
        state = mode == .selfie ? .document : .done
    }

    /// Hook for QualityCheck (C): called after every capture. Nothing yet.
    func onCaptured(image: UIImage, mode: CaptureMode) {}

    private func clearPhotos() {
        selfieImage = nil
        documentImage = nil
    }
}
