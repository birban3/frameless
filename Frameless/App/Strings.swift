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
    static let documentIntro = "Step 2 of 3: your ID card. Take your ID card and place it on a table. Then hold the phone flat above it."
    static let turnCardOver = "Now turn the card over."
    static let turnCardOverReminder = "Please turn the card over."
    static let confirmIntro = "Step 3 of 3: your details. Reading the card, one moment."

    // Details (step 3)
    static let stillReading = "Still reading."
    static let couldNotRead = "I couldn't read the card."
    static let scanBackAgain = "Let's scan the back of the card again."
    static let sayYesOrNo = "Is this correct? Say yes or no."
    static let tapYesOrNo = "You can also tap Yes or No at the bottom of the screen."
    static let tapOnlyYesOrNo = "Is this correct? Tap Yes or No at the bottom of the screen."
    static let identityComplete = "Identity check complete."
    static let savedOnPhone = "Your details are saved on this phone only."
    static let doubleCheck = "Please double-check them: the card's code could not confirm them."
    static let detailsNotRead = "The details could not be read. They will need a manual check."

    static func expired(_ date: CalendarDate) -> String {
        "This card expired in \(monthName(date.month)) \(date.year)."
    }

    /// Every detail, values only, like a sentence: "Bianca Rossi, born 30 December 1964, female, Italian,
    /// document C, A, 0, …, valid until 30 December 2032." Said once, before confirming (and on "Read again").
    static func allDetails(_ data: IdentityData) -> String {
        var parts = [fullName(data)]
        if let birth = data.birthDate { parts.append("born \(spoken(birth))") }
        if !data.sex.isEmpty { parts.append(sexName(data.sex)) }
        if !data.nationality.isEmpty { parts.append(nationalityName(data.nationality)) }
        parts.append("document \(spelled(data.documentNumber))")
        if let expiry = data.expiryDate { parts.append("valid until \(spoken(expiry))") }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ") + "."
    }

    /// "Anna Maria Eriksson".
    static func fullName(_ data: IdentityData) -> String {
        [data.givenNames, data.surname].filter { !$0.isEmpty }.map { $0.capitalized }.joined(separator: " ")
    }

    /// Before confirming: expiry warning, every field, a warning if not checked, the question.
    static func confirmQuestion(_ data: IdentityData, expired: Bool, canListen: Bool) -> String {
        var parts: [String] = []
        if expired, let expiry = data.expiryDate { parts.append(Spoken.expired(expiry)) }
        parts.append(allDetails(data))
        if !data.verified { parts.append(doubleCheck) }
        parts.append(canListen ? sayYesOrNo : tapOnlyYesOrNo)
        return parts.joined(separator: " ")
    }

    /// "Read again" on the final screen.
    static func readAgain(_ data: IdentityData?, expired: Bool) -> String {
        guard let data else { return detailsNotRead }
        return ([allDetails(data)] + (expired ? ["This card has expired."] : []) + (data.verified ? [] : [doubleCheck]))
            .joined(separator: " ")
    }

    /// Final screen: only that it's finished (the details were read once, before confirming).
    static func checkFinished(saved: Bool) -> String {
        [identityComplete, saved ? savedOnPhone : detailsNotRead].joined(separator: " ")
    }

    /// "30 December 1964".
    static func spoken(_ date: CalendarDate) -> String {
        "\(date.day) \(monthName(date.month)) \(date.year)"
    }

    /// One character at a time, so letters and digits are read out one by one.
    static func spelled(_ text: String) -> String {
        text.map(String.init).joined(separator: ", ")
    }

    static func sexName(_ code: String) -> String {
        switch code {
        case "F": "female"
        case "M": "male"
        default: "not specified"
        }
    }

    static func nationalityName(_ code: String) -> String {
        code == "ITA" ? "Italian" : spelled(code)
    }

    static func monthName(_ month: Int) -> String {
        let names = ["January", "February", "March", "April", "May", "June", "July", "August", "September",
                     "October", "November", "December"]
        return (1...12).contains(month) ? names[month - 1] : "month \(month)"
    }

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
    static let startHint = "Takes a selfie and photos of your ID card, then reads your details for you to confirm."

    // Capture
    static let selfieTitle = "Selfie"
    static let documentTitle = "ID card"
    static let cardSecondSideTitle = "ID card, other side"
    static let cardBackAgainTitle = "ID card, back"
    static let cardFront = "ID card front"
    static let cardBack = "ID card back"
    static let startOver = "Start over"
    static let startOverHint = "Restarts the identity check from the selfie."
    static let cameraOff = "Camera access is off."
    static let openSettings = "Open Settings"
    static let noCamera = "No camera on this device."
    static let cameraPaused = "Camera paused."
    static func cameraError(_ message: String) -> String { "Camera error: \(message)" }
    static let switchingCamera = "Switching camera…"
    static let turnCardOver = "Turn the card over"

    // Details (step 3)
    static let stepThree = "Step 3 of 3"
    static let confirmTitle = "Your details"
    static let readingCard = "Reading the card…"
    static let listening = "Listening: say yes or no"
    static let yes = "Yes"
    static let no = "No"
    static let yesHint = "The details are correct. Saves them on this phone."
    static let noHint = "The details are wrong. Scans the back of the card again."
    static let surname = "Surname"
    static let givenNames = "Name"
    static let birthDate = "Date of birth"
    static let sex = "Sex"
    static let nationality = "Nationality"
    static let documentNumber = "Document number"
    static let expiryDate = "Valid until"
    static let expired = "Expired"
    static let verified = "Read from the card's code: all checks passed."
    static let notVerified = "Not confirmed by the card's code: please double-check."

    // Done
    static let resultTitle = "Identity check complete"
    static let savedOnPhone = "Saved on this phone only."
    static let detailsNotRead = "Details not read: manual check needed."
    static let readAgain = "Read again"
    static let readAgainHint = "Reads all the details aloud again."
    static func photoLabel(_ name: String, missing: Bool) -> String { missing ? "\(name) photo missing" : "\(name) photo" }
    /// "30 Dec 1964" on screen (the voice says the full month).
    static func date(_ date: CalendarDate?) -> String {
        guard let date else { return "–" }
        return "\(date.day) \(String(Spoken.monthName(date.month).prefix(3))) \(date.year)"
    }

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
