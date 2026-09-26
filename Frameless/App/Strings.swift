import Foundation

// Every phrase the app speaks and every piece of text on screen, in English, in one place.

// MARK: - Spoken

/// Everything said out loud. Short and non-visual.
nonisolated enum Spoken {
    /// Language of the synthesized voice and of VoiceOver announcements.
    static let language = "en-US"

    // Steps ("Step N of 3": 1 selfie, 2 ID card, 3 confirm the data)
    static let selfieIntro = "Step 1 of 3: your selfie. Hold the phone at eye level, in front of your face."
    static let selfieDone = "Great, your selfie is done."
    static let documentIntro = "Step 2 of 3: your ID card. Place the card on a table and hold the phone above it."
    static let turnCardOver = "Good. Now turn the card over."
    static let finished = "All photos are taken."

    // Photo check
    static let photoTakenChecking = "Photo taken. Checking it, one moment."
    static let stillChecking = "Still checking."
    static let photoAccepted = "Photo accepted."
    static let offlineCheck = "Offline check."
    static let tryAgain = "Let's try again."
    static let movingOn = "Moving on. This photo will need a manual check."
    /// Said only if changing camera takes more than a second.
    static func switchingCamera(toBack: Bool) -> String {
        "Switching to the \(toBack ? "back" : "front") camera, one moment."
    }
    // Offline check (local rules)
    static let photoClear = "The photo is clear."
    static let tooDark = "It's too dark. Move to a brighter place."
    static let tooBright = "Too much light. Turn away from the lamp or window."
    static let blurry = "The photo is blurred. Hold the phone still."

    /// Said when Claude's verdict comes without a phrase.
    static func verdictFallback(problem: String?, mode: CaptureMode) -> String {
        switch problem {
        case nil: photoClear
        case "no_face": "No face found. Hold the phone in front of your face."
        case "multiple_faces": "More than one face. Only you should be in front of the phone."
        case "face_cut_off": "Part of your face is cut off. Move the phone back a little."
        case "face_too_small": "Your face is too small. Bring the phone closer."
        case "face_covered": "Something is covering your face. Move your hands and hair away."
        case "face_turned": faceThePhone
        case "eyes_closed": "Keep your eyes open."
        case "no_card": "No card found. Place the card on the table under the phone."
        case "card_too_small": "The card is too small. Lower the phone a little."
        case "corners_cut_off": "A corner of the card is cut off. Raise the phone a little."
        case "card_covered": "Something is covering the card. Move your fingers away."
        case "glare": glare
        case "text_unreadable": "The text is not readable. Hold the phone still and flat."
        case "too_dark": tooDark
        case "too_bright": tooBright
        case "blurry": blurry
        case "possible_recapture": mode == .selfie ? "Use your real face, not a picture." : "Use the real card, not a picture."
        default: "The photo is not good enough. Let's try again."
        }
    }

    // Capture hints: selfie
    static let noFace = "No face. Move the phone slowly."
    static let faceThePhone = "Face the phone."
    static let raiseToEyeLevel = "Raise the phone to eye level."
    static let lowerToEyeLevel = "Lower the phone to eye level."
    static let holdUpright = "Hold the phone upright."
    static let moreLight = "More light, please."
    static let holdStill = "Hold still."

    // Capture hints: ID card
    static let noCard = "No card. Move the phone slowly."
    static let holdFlat = "Hold the phone flat, parallel to the card."
    static let glare = "Glare on the card. Tilt it slightly."
    static let sameSide = "That's the same side. Please turn the card over."
    static let cameraOff = "Camera access is off. Turn it on in Settings."
}

/// The phrases the guidance voice picks from on its own (see `SpeechCoach`).
/// Same `Position` semantics for both steps; only the words change.
enum Phrase: CaseIterable {
    case closer, farther
    case moveLeft, moveRight
    case moveUp, moveDown
    case holdStill
    case done

    func text(for mode: CaptureMode) -> String {
        switch (self, mode) {
        // Selfie: phone held up in front of the face.
        case (.closer, .selfie): "Closer."
        case (.farther, .selfie): "Farther."
        case (.moveUp, .selfie): "Move up."
        case (.moveDown, .selfie): "Move down."
        // ID card: phone flat above the table. "Forward/back" = towards the top/bottom edge of the phone.
        case (.closer, .document): "Lower the phone."
        case (.farther, .document): "Raise the phone."
        case (.moveUp, .document): "Move the phone forward."
        case (.moveDown, .document): "Move the phone back."
        // Both
        case (.moveLeft, _): "Move left."
        case (.moveRight, _): "Move right."
        case (.holdStill, _): "Hold still."
        case (.done, _): "Done."
        }
    }
}

// MARK: - On screen

nonisolated enum ScreenText {
    // Intro
    static let appName = "Frameless"
    static let tagline = "Selfie and ID photo, guided by vibration and voice."
    static let start = "Start identity check"
    static let startHint = "Takes a selfie, then a photo of your ID card."

    // Capture
    static let selfieTitle = "Selfie"
    static let documentTitle = "ID card"
    static let cardSecondSideTitle = "ID card, other side"
    static let cardFront = "ID card front"
    static let cardBack = "ID card back"
    static let cardUnknownSide = "ID card"
    static let startOver = "Start over"
    static let startOverHint = "Restarts the identity check from the selfie."
    static let cameraOff = "Camera access is off."
    static let openSettings = "Open Settings"
    static let noCamera = "No camera on this device."
    static let cameraPaused = "Camera paused."
    static func cameraError(_ message: String) -> String { "Camera error: \(message)" }
    static let switchingCamera = "Switching camera…"

    // Done
    static let allDone = "All done"
    static let restart = "Restart"
    static let restartHint = "Starts the identity check again from the selfie."
    static func photoLabel(_ name: String, missing: Bool) -> String { missing ? "\(name) photo missing" : "\(name) photo" }

    // Debug
    static let debug = "Debug"
    static let hideDebug = "Hide debug"
    static let close = "Done"
    static let captureSection = "Capture"
    static let captureOverlay = "Capture overlay"
    static let captureNow = "Capture now"
    static let guidanceSection = "Guidance"
    static let guidanceDebug = "Guidance debug"

    // Guidance debug screen
    static let guidanceTitle = "Guidance"
    static let sliderX = "dx, horizontal"
    static let sliderY = "dy, vertical"
    static let sliderDistance = "distance"
    static let readyToggle = "Ready, all aligned"
    static let voiceToggle = "Guidance voice"
    static let startButton = "Start"
    static let stopButton = "Stop"
    static let lockOnButton = "Lock-on"
    static let testVoiceButton = "Test voice"
    static let simulateButton = "Simulate approach"
    static let simulateHint = "Brings the values to zero in 6 seconds, then locks on."
    static let intensity = "intensity"
    static let sharpness = "sharpness"
    static let pulseEvery = "pulse every"
    static let instruction = "phrase"
    static let spoken = "spoken"
    static let locked = "LOCKED"
    static let paused = "paused, no data"
    static let running = "running"
    static let stopped = "stopped"
    static let simulating = "simulating"
    static let noHaptics = "no vibration on this device"
}
