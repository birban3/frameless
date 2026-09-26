import Observation
import UIKit

/// Steps of the identity check, in order.
enum FlowState {
    case intro, selfie, cardFirstSide, cardSecondSide, done

    /// Short, non-visual phrase spoken when the step starts.
    /// "Photo accepted." (or the verdict) is said by CaptureController right before.
    var announcement: String? {
        switch self {
        case .intro: nil
        case .selfie: Spoken.selfieIntro
        case .cardFirstSide: [Spoken.selfieDone, Spoken.documentIntro].joined(separator: " ")
        case .cardSecondSide: Spoken.turnCardOver
        case .done: Spoken.finished
        }
    }

    var captureMode: CaptureMode? {
        switch self {
        case .selfie: .selfie
        case .cardFirstSide, .cardSecondSide: .document
        case .intro, .done: nil
        }
    }
}

/// Holds the current step and the photos taken so far.
@Observable
final class FlowController {
    private(set) var state: FlowState = .intro
    private(set) var selfie: CapturedPhoto?
    /// ID card sides in the order they were taken (either side can come first).
    private(set) var cardFirstSide: CapturedPhoto?
    private(set) var cardSecondSide: CapturedPhoto?

    func start() {
        clearPhotos()
        state = .selfie
    }

    func restart() {
        clearPhotos()
        state = .intro
    }

    /// Stores a checked photo (accepted, or kept after the last retake) and moves to the next step.
    func didCapture(_ photo: CapturedPhoto) {
        switch state {
        case .selfie:
            selfie = photo
            state = .cardFirstSide
        case .cardFirstSide:
            cardFirstSide = photo
            state = .cardSecondSide
        case .cardSecondSide:
            cardSecondSide = photo
            state = .done
        case .intro, .done:
            break
        }
    }

    /// The card side taken first, so the second step asks for the other one.
    var sideToAvoid: CardSide? {
        state == .cardSecondSide ? cardFirstSide?.cardSide : nil
    }

    private func clearPhotos() {
        selfie = nil
        cardFirstSide = nil
        cardSecondSide = nil
    }
}
