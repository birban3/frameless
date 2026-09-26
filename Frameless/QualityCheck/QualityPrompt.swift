import Foundation

/// Why a photo is being checked.
nonisolated enum CheckContext: Sendable {
    /// A photo that was just taken: accept it or retake it.
    case captured
    /// A live frame after a long wait without `ready`: what's in the way, and what to do.
    case stuck
}

/// What Claude is told, the JSON schema its answer must follow (= `QualityVerdict`), and the request body.
/// Foundation only, so the model comparison tool can use exactly the same request.
nonisolated enum QualityPrompt {
    /// `problem` codes Claude can return.
    static let problems = [
        "no_face", "multiple_faces", "face_cut_off", "face_too_small", "face_covered", "face_turned", "eyes_closed",
        "no_card", "card_too_small", "corners_cut_off", "card_covered", "glare", "text_unreadable",
        "too_dark", "too_bright", "blurry", "possible_recapture", "other",
    ]

    /// Messages API body for one check. Options differ per model family:
    /// `effort` is rejected by Haiku 4.5; server-side refusal fallback applies to Opus 5 / Fable.
    static func requestBody(model: String, maxTokens: Int, content: [[String: Any]]) -> [String: Any] {
        var outputConfig: [String: Any] = ["format": ["type": "json_schema", "schema": schema]]
        if !model.hasPrefix("claude-haiku") { outputConfig["effort"] = "low" }
        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "output_config": outputConfig,
            "system": system,
            "messages": [["role": "user", "content": content]],
        ]
        if usesFallbacks(model: model) { body["fallbacks"] = "default" }
        return body
    }

    /// A request declined by Claude's safety classifiers is re-run server-side on the recommended fallback model.
    static func betaHeader(model: String) -> String? {
        usesFallbacks(model: model) ? "server-side-fallback-2026-07-01" : nil
    }

    private static func usesFallbacks(model: String) -> Bool {
        model.hasPrefix("claude-opus-5") || model.hasPrefix("claude-fable")
    }

    static let system = """
    You check photos for Frameless, an iOS app that helps blind and low-vision people take a selfie and photos of \
    their Italian identity card (CIE, an ID-1 polycarbonate card) for an identity check. The person cannot see the \
    screen. Your verdict decides whether the photo is accepted or retaken, and your `action` is read aloud.

    Answer with the JSON object only.

    `ok` is true only if every criterion for this photo type passes. If several things are wrong, report the one that \
    matters most in `problem` and give the fix for it in `action`. `problem` is "none" when ok is true.

    `action` is never empty: English, at most 20 words, one or two short sentences. Say what is wrong and exactly how to fix it \
    physically: how to move the phone, the card, a hand or the head, or what to change in the room. Never use visual \
    language: no "look", "see", "watch", no colours, no positions on the screen. When ok is true, a short \
    confirmation such as "The photo is clear."

    Directions always mean moving the PHONE:
    - Selfie: the image is mirrored, like a mirror. Face cut at the top edge: "move the phone up". Cut at the bottom \
    (chin): "move the phone down". Cut at the right edge of the image: "move the phone right"; left edge: "move the \
    phone left". Face too small: "bring the phone closer". Too big: "move the phone farther away".
    - ID card: the phone is held flat above a table; the top of the image points away from the person. Card cut at the \
    top edge: "move the phone forward"; bottom edge: "move the phone back"; right edge: "move the phone right"; left \
    edge: "move the phone left". Card too small: "lower the phone". Too big: "raise the phone".

    Selfie criteria: exactly one face; the whole face from forehead to chin inside the photo; large enough to \
    recognise; roughly frontal; eyes open; enough even light, no strong backlight; sharp, not blurred; nothing \
    covering the face (hands, fingers, hair over the eyes, mask, sunglasses, objects). Fill details.faceRatio (face \
    width divided by image width) and details.eyesOpen; set cornersVisible and glareOnText to null and side to "none".

    ID card criteria: all four corners inside the photo; nothing covering the card (fingers, a hand, objects); no \
    glare or reflection over the portrait, the numbers or the text; text sharp and readable; card flat and seen from \
    above. details.side is "front" (portrait photo, name, card number) or "back" (three machine-readable lines with \
    <<< characters); either side is acceptable. Fill cornersVisible, glareOnText, blur and side; set faceRatio and \
    eyesOpen to null.

    Recapture (a signal, not a security check): if the photo shows a screen (moiré, pixel grid, display edges, screen \
    glare) or a printed picture or photocopy (paper edges, flat printed texture) instead of a real face or a real \
    card, ok is false and problem is "possible_recapture", with an action such as "Use your real face, not a \
    picture." or "Use the real card, not a picture."
    """

    static func task(mode: CaptureMode, context: CheckContext) -> String {
        let subject = mode == .selfie
            ? "Photo type: selfie, taken with the front camera by the person holding the phone."
            : "Photo type: ID card (CIE) on a table, taken with the rear camera held flat above it."
        let purpose = switch context {
        case .captured:
            "This photo was just taken automatically. Decide: accept it (ok true) or retake it (ok false, with the fix)."
        case .stuck:
            "This is a live camera frame: the app has waited 15 seconds for a good frame and the person seems stuck. " +
            "In action, say the single main thing preventing a good photo and what to do, for example " +
            "\"Chin cut off. Move the phone down.\" ok is true only if this frame itself would be acceptable."
        }
        return subject + " " + purpose
    }

    /// `QualityVerdict` as a JSON schema. Structured outputs need every property listed in `required`
    /// and `additionalProperties: false`; optional values are nullable instead.
    static var schema: [String: Any] {
        [
        "type": "object",
        "additionalProperties": false,
        "required": ["ok", "problem", "action", "details"],
        "properties": [
            "ok": ["type": "boolean"],
            // Plain enums with "none" instead of nullable ones: nullable enums garbled the output in testing.
            "problem": ["type": "string", "enum": problems + ["none"]],
            "action": ["type": "string"],
            "details": [
                "type": "object",
                "additionalProperties": false,
                "required": ["cornersVisible", "glareOnText", "blur", "faceRatio", "eyesOpen", "side"],
                "properties": [
                    "cornersVisible": nullable(["type": "boolean"]),
                    "glareOnText": nullable(["type": "boolean"]),
                    "blur": nullable(["type": "boolean"]),
                    "faceRatio": nullable(["type": "number"]),
                    "eyesOpen": nullable(["type": "boolean"]),
                    "side": ["type": "string", "enum": ["front", "back", "none"]],
                ] as [String: Any],
            ] as [String: Any],
        ] as [String: Any],
        ]
    }

    private static func nullable(_ schema: [String: Any]) -> [String: Any] {
        ["anyOf": [schema, ["type": "null"]]]
    }
}
