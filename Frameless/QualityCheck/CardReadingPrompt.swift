import Foundation

/// Claude's answer when it reads the card (fallback when the MRZ check digits don't all match).
nonisolated struct CardReading: Decodable, Sendable {
    var readable: Bool
    var surname: String
    var given_names: String
    var document_number: String
    /// "YYYY-MM-DD" or "".
    var birth_date: String
    /// "M", "F" or "".
    var sex: String
    /// ICAO 3-letter code or "".
    var nationality: String
    var expiry_date: String
}

/// Request for reading the holder's details from the two card photos. Foundation only.
nonisolated enum CardReadingPrompt {
    static func requestBody(model: String, maxTokens: Int, content: [[String: Any]]) -> [String: Any] {
        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema]],
            "system": system,
            "messages": [["role": "user", "content": content]],
        ]
        if QualityPrompt.betaHeader(model: model) != nil { body["fallbacks"] = "default" }
        return body
    }

    static let system = """
    You read the holder's details from photos of their own Italian identity card (CIE) for Frameless, an app that \
    helps blind people complete an identity check. The person will hear the details and confirm them. \
    Transcribe exactly what is printed; never guess or complete a value you cannot read: use an empty string instead. \
    The back of the card has a machine-readable zone (three lines with <<< characters): prefer it when it is legible, \
    and use the printed front to resolve characters it gets wrong. Dates as YYYY-MM-DD. Sex as M or F. \
    Nationality as the three-letter code (ITA for Italian). Names in capital letters, as printed. \
    `readable` is false only if neither photo shows a readable identity card.
    """

    static let task = "Read the holder's details from these two photos of the same identity card (front and back)."

    static var schema: [String: Any] {
        let fields = ["surname", "given_names", "document_number", "birth_date", "sex", "nationality", "expiry_date"]
        var properties: [String: Any] = ["readable": ["type": "boolean"]]
        for field in fields { properties[field] = ["type": "string"] }
        return [
            "type": "object",
            "properties": properties,
            "required": ["readable"] + fields,
            "additionalProperties": false,
        ]
    }
}
