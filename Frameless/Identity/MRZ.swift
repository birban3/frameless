import CoreGraphics
import Foundation
import UIKit
import Vision

// MARK: - Parser

/// TD1 machine-readable zone (ID-1 cards such as the Italian CIE): 3 lines of 30 characters, ICAO 9303 part 5.
///
///     I<UTOD231458907<<<<<<<<<<<<<<<      code, issuing state, document number + check, optional data
///     7408122F1204159UTO<<<<<<<<<<<6      birth + check, sex, expiry + check, nationality, optional, composite check
///     ERIKSSON<<ANNA<MARIA<<<<<<<<<<      surname << given names      (ICAO 9303 example)
nonisolated enum MRZ {
    nonisolated struct Parsed: Sendable {
        var data: IdentityData
        /// Check digits that match: document number, birth date, expiry date, composite (0…4).
        var checksPassed: Int
        var allChecksPassed: Bool { checksPassed == 4 }
    }

    static let lineLength = 30

    /// nil if the lines don't look like a TD1 zone at all.
    static func parse(_ lines: [String]) -> Parsed? {
        guard lines.count == 3 else { return nil }
        let first = Array(fit(clean(lines[0])))
        let second = Array(fitSecondLine(clean(lines[1])))
        let third = Array(fit(fixFillers(clean(lines[2]))))
        guard first.count == lineLength, second.count == lineLength, third.count == lineLength else { return nil }

        // Line 1
        let issuer = letters(first[2..<5])
        var number = String(first[5..<14])
        let numberCheck = digits(first[14..<15])
        // Italian CIE numbers are 2 letters, 5 digits, 2 letters: fix OCR swaps like O/0, I/1, S/5.
        if checkDigit(number) != Int(numberCheck), issuer == "ITA" {
            let fixed = letters(number.prefix(2)) + digits(number.dropFirst(2).prefix(5)) + letters(number.dropFirst(7))
            if checkDigit(fixed) == Int(numberCheck) { number = fixed }
        }
        // Line 2
        let birth = digits(second[0..<6]), birthCheck = digits(second[6..<7])
        let sex = second[7]
        let expiry = digits(second[8..<14]), expiryCheck = digits(second[14..<15])
        let nationality = letters(second[15..<18])
        let optional = String(second[18..<29])
        let compositeCheck = digits(second[29..<30])

        let composite = number + numberCheck + String(first[15..<30]) + birth + birthCheck + expiry + expiryCheck + optional
        let checks = [
            checkDigit(number) == Int(numberCheck),
            checkDigit(birth) == Int(birthCheck),
            checkDigit(expiry) == Int(expiryCheck),
            checkDigit(composite) == Int(compositeCheck),
        ]

        // Line 3: SURNAME<<GIVEN<NAMES
        let name = String(third)
        let parts = name.components(separatedBy: "<<").filter { !$0.isEmpty }
        let surname = words(letters(parts.first ?? ""))
        let given = words(letters(parts.dropFirst().joined(separator: "<")))

        let data = IdentityData(
            surname: surname,
            givenNames: given,
            documentNumber: number.replacingOccurrences(of: "<", with: ""),
            birthDate: date(birth, pastOnly: true),
            sex: sex == "M" || sex == "F" ? String(sex) : "",
            nationality: nationality.replacingOccurrences(of: "<", with: ""),
            expiryDate: date(expiry, pastOnly: false),
            source: .mrz,
            verified: !checks.contains(false))
        return Parsed(data: data, checksPassed: checks.filter { $0 }.count)
    }

    /// ICAO 9303 check digit: weights 7, 3, 1; digits as themselves, A–Z = 10–35, "<" = 0.
    static func checkDigit<S: StringProtocol>(_ text: S) -> Int {
        let weights = [7, 3, 1]
        var sum = 0
        for (index, character) in text.enumerated() {
            let value: Int
            if let digit = character.wholeNumberValue {
                value = digit
            } else if let ascii = character.asciiValue, character.isUppercase {
                value = Int(ascii) - 55   // A = 65 → 10
            } else {
                value = 0
            }
            sum += value * weights[index % 3]
        }
        return sum % 10
    }

    // MARK: Cleaning OCR text

    /// Uppercase, no spaces; the look-alikes OCR uses for "<" mapped back to it.
    static func clean(_ text: String) -> String {
        text.uppercased()
            .replacingOccurrences(of: "«", with: "<<")
            .replacingOccurrences(of: "‹", with: "<")
            .filter { $0 == "<" || ($0.isASCII && ($0.isLetter || $0.isNumber)) }
    }

    /// Lines 1 and 3 end with fillers: pad or trim to 30.
    private static func fit(_ line: String) -> String {
        line.count >= lineLength ? String(line.prefix(lineLength)) : line + String(repeating: "<", count: lineLength - line.count)
    }

    /// Line 2 ends with the composite check digit: pad or trim inside the optional data, never at the end.
    private static func fitSecondLine(_ line: String) -> String {
        guard line.count != lineLength, line.count >= 20, let last = line.last else { return line }
        let body = line.dropLast()
        return line.count > lineLength
            ? String(body.prefix(lineLength - 1)) + String(last)
            : String(body) + String(repeating: "<", count: lineLength - line.count) + String(last)
    }

    /// Trailing fillers OCR'd as "K" ("ROSSI<<BIANCA<<<K<<KK"): the last run of "<" and "K" becomes all "<",
    /// except K's right after the last name letter ("ERIK<<<<"). K's inside the names are never touched.
    private static func fixFillers(_ line: String) -> String {
        let characters = Array(line)
        var start = characters.count
        while start > 0, characters[start - 1] == "<" || characters[start - 1] == "K" { start -= 1 }
        while start < characters.count, characters[start] == "K" { start += 1 }   // part of the name
        return String(characters[..<start]) + String(repeating: "<", count: characters.count - start)
    }

    private static let toDigit: [Character: Character] = ["O": "0", "Q": "0", "D": "0", "I": "1", "L": "1", "T": "1",
                                                           "Z": "2", "S": "5", "G": "6", "B": "8"]
    private static let toLetter: [Character: Character] = ["0": "O", "1": "I", "2": "Z", "4": "A", "5": "S", "6": "G", "8": "B"]

    private static func digits<S: Sequence<Character>>(_ characters: S) -> String {
        String(characters.map { toDigit[$0] ?? $0 })
    }

    private static func letters<S: Sequence<Character>>(_ characters: S) -> String {
        String(characters.map { toLetter[$0] ?? $0 })
    }

    /// "BIANCA<MARIA" → "BIANCA MARIA".
    private static func words(_ text: String) -> String {
        text.split(separator: "<").joined(separator: " ")
    }

    /// YYMMDD. Birth dates are in the past (65 → 1965); expiry dates are 20YY.
    private static func date(_ text: String, pastOnly: Bool) -> CalendarDate? {
        guard text.count == 6, let yy = Int(text.prefix(2)), let mm = Int(text.dropFirst(2).prefix(2)),
              let dd = Int(text.suffix(2))
        else { return nil }
        let thisYear = CalendarDate.today().year % 100
        let year = pastOnly && yy > thisYear ? 1900 + yy : 2000 + yy
        let date = CalendarDate(year: year, month: mm, day: dd)
        return date.isValid ? date : nil
    }
}

// MARK: - Reading from a photo

nonisolated enum MRZReader {
    /// OCR candidates tried per line (3 lines → up to 27 combinations, checked with the check digits).
    static let candidatesPerLine = 3
    /// Shortest OCR line taken as an MRZ line.
    static let minLineLength = 24

    /// The best TD1 zone in `image` (straightened back of the card: the zone is in the bottom half),
    /// or nil. Tries the bottom half first, then the whole image.
    static func read(_ image: UIImage) -> MRZ.Parsed? {
        guard let cgImage = image.cgImage else { return nil }
        var best: MRZ.Parsed?
        for region in [CGRect(x: 0, y: 0, width: 1, height: 0.55), CGRect(x: 0, y: 0, width: 1, height: 1)] {
            if let parsed = read(cgImage, region: region), parsed.checksPassed > (best?.checksPassed ?? -1) {
                best = parsed
            }
            if best?.allChecksPassed == true { break }
        }
        return best
    }

    private static func read(_ image: CGImage, region: CGRect) -> MRZ.Parsed? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        request.regionOfInterest = region   // Vision: normalized, origin bottom-left
        try? VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])

        // MRZ-looking lines, top to bottom; the zone is the last three.
        let lines = (request.results ?? [])
            .sorted { $0.boundingBox.midY > $1.boundingBox.midY }
            .map { observation in observation.topCandidates(candidatesPerLine).map { MRZ.clean($0.string) } }
            .filter { candidates in candidates.first.map { $0.count >= minLineLength } ?? false }
        guard lines.count >= 3 else { return nil }
        let zone = Array(lines.suffix(3))

        var best: MRZ.Parsed?
        for first in zone[0] {
            for second in zone[1] {
                for third in zone[2] {
                    guard let parsed = MRZ.parse([first, second, third]) else { continue }
                    if parsed.checksPassed > (best?.checksPassed ?? -1) { best = parsed }
                    if parsed.allChecksPassed { return parsed }
                }
            }
        }
        return best
    }
}
