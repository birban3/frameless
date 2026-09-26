import Observation
import UIKit

/// Steps of the identity check, in order.
enum FlowState {
    case intro, selfie, cardFirstSide, cardSecondSide
    /// Step 3: the details read from the card, confirmed with yes or no.
    case confirm
    /// "No" (or unreadable): the back of the card again, then `confirm` again.
    case rescanBack
    case done

    /// Short, non-visual phrase spoken when the step starts.
    /// "Photo accepted." (or the verdict) is said by CaptureController right before.
    /// The final screen reads everything out itself.
    var announcement: String? {
        switch self {
        case .intro, .done: nil
        case .selfie: Spoken.selfieIntro
        case .cardFirstSide: [Spoken.selfieDone, Spoken.documentIntro].joined(separator: " ")
        case .cardSecondSide: Spoken.turnCardOver
        case .confirm: Spoken.confirmIntro
        case .rescanBack: Spoken.scanBackAgain
        }
    }

    var captureMode: CaptureMode? {
        switch self {
        case .selfie: .selfie
        case .cardFirstSide, .cardSecondSide, .rescanBack: .document
        case .intro, .confirm, .done: nil
        }
    }
}

/// Holds the current step, the photos taken so far and the confirmed details.
@Observable
final class FlowController {
    /// Unreadable details: scan the back again this many times, then finish without them.
    static let maxRescansWhenUnreadable = 1

    private(set) var state: FlowState = .intro
    private(set) var selfie: CapturedPhoto?
    /// ID card sides in the order they were taken (either side can come first).
    private(set) var cardFirstSide: CapturedPhoto?
    private(set) var cardSecondSide: CapturedPhoto?
    /// Confirmed with "yes" (nil if they couldn't be read).
    private(set) var identity: IdentityData?
    private var unreadableCount = 0

    func start() {
        clearAll()
        state = .selfie
    }

    func restart() {
        clearAll()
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
            state = .confirm
        case .rescanBack:
            if backIsFirst { cardFirstSide = photo } else { cardSecondSide = photo }
            state = .confirm
        case .intro, .confirm, .done:
            break
        }
    }

    /// "Yes": keep the details and finish.
    func confirmed(_ data: IdentityData) {
        identity = data
        state = .done
    }

    /// "No": scan the back again.
    func rejected() {
        state = .rescanBack
    }

    /// The details couldn't be read: scan the back again once, then finish without them.
    /// true = scanning again.
    @discardableResult
    func unreadable() -> Bool {
        unreadableCount += 1
        state = unreadableCount <= Self.maxRescansWhenUnreadable ? .rescanBack : .done
        return state == .rescanBack
    }

    /// The side the next card photo must not be: the one already taken, or the front when rescanning the back.
    var sideToAvoid: CardSide? {
        switch state {
        case .cardSecondSide: cardFirstSide?.cardSide
        case .rescanBack: .front
        default: nil
        }
    }

    /// Which photo is the back: the side seen (Claude or the camera), else the second one.
    private var backIsFirst: Bool {
        cardFirstSide?.cardSide == .back || cardSecondSide?.cardSide == .front
    }

    var cardFront: CapturedPhoto? { backIsFirst ? cardSecondSide : cardFirstSide }
    var cardBack: CapturedPhoto? { backIsFirst ? cardFirstSide : cardSecondSide }

    private func clearAll() {
        selfie = nil
        cardFirstSide = nil
        cardSecondSide = nil
        identity = nil
        unreadableCount = 0
    }
}
