import Foundation

/// Messaggio da Capture (A) a Guidance (B). Valori normalizzati.
struct Position {
    var dx: Double        // -1 = troppo a sinistra, +1 = troppo a destra (riferito a come muovere il TELEFONO)
    var dy: Double        // -1 = troppo in basso,   +1 = troppo in alto
    var distance: Double  // -1 = troppo lontano,    +1 = troppo vicino
    var ready: Bool       // tutto allineato
}

enum CaptureMode: String, Codable { case selfie, document }

/// Giudizio di QualityCheck (C) su una foto già scattata.
struct QualityVerdict: Codable {
    var ok: Bool
    var problem: String?
    var action: String          // max 20 parole, da leggere ad alta voce, linguaggio NON visivo
    var details: Details
    struct Details: Codable {
        var cornersVisible: Bool?
        var glareOnText: Bool?
        var blur: Bool?
        var faceRatio: Double?
        var eyesOpen: Bool?
        var side: String?       // "front" | "back"
    }
}

/// Interfaccia che Guidance (B) espone ad App (A).
protocol GuidanceOutput {
    func update(_ position: Position)
    func lockOn()
    func speak(_ text: String)
    func stop()
}
