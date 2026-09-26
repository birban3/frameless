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
    static let photoAccepted = "Photo accepted."
    static let finished = "Both photos are taken."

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
    static let holdFlat = "Hold the phone flat."
    static let glare = "Glare on the card. Tilt it slightly."
    static let backSide = "This is the back. Turn the card over."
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
    static let startOver = "Start over"
    static let startOverHint = "Restarts the identity check from the selfie."
    static let cameraOff = "Camera access is off."
    static let openSettings = "Open Settings"
    static let noCamera = "No camera on this device."
    static let cameraPaused = "Camera paused."
    static func cameraError(_ message: String) -> String { "Camera error: \(message)" }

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
