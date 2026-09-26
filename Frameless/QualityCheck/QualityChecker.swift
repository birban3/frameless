import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// A verdict and where it came from.
nonisolated struct CheckResult: Sendable {
    var verdict: QualityVerdict
    /// true = Claude didn't answer (no key, no network, timeout, error, refusal): local rules decided.
    var offline: Bool
}

// MARK: - Tuning

nonisolated enum QualityTuning {
    /// Claude model with vision: change it here. Per-model request options are in `QualityPrompt.requestBody`.
    /// Comparison on the same 7 test images: claude-opus-5 (low effort) 2.6–3.8 s, all verdicts right;
    /// claude-sonnet-5 2.6–3.1 s, mixed-up directions; claude-haiku-4-5 1.4–3.0 s, wrong directions and
    /// false "possible_recapture". Opus stays: the faster ones weren't equivalent.
    static let model = "claude-opus-5"
    /// Seconds before giving up on Claude and using the local rules.
    static let timeout: TimeInterval = 8
    /// Room for adaptive thinking plus the short JSON answer.
    static let maxTokens = 2048
    /// Longest side of the image sent to Claude, and its JPEG quality.
    static let imageMaxSide: CGFloat = 1024
    static let jpegQuality: CGFloat = 0.8

    /// Reading the card's details (fallback when the MRZ check digits don't match): slower, bigger images.
    static let readingTimeout: TimeInterval = 20
    static let readingImageMaxSide: CGFloat = 1600

    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let apiVersion = "2023-06-01"
}

// MARK: - Checker

/// Checks photos with Claude; when Claude can't answer, the local rules decide.
nonisolated final class QualityChecker: Sendable {
    private let apiKey: String?
    private let session: URLSession
    private let readingSession: URLSession

    init(bundle: Bundle = .main) {
        apiKey = Self.loadKey(from: bundle)
        session = Self.session(timeout: QualityTuning.timeout)
        readingSession = Self.session(timeout: QualityTuning.readingTimeout)
        print("[Quality] API key \(apiKey == nil ? "missing: local rules only" : "found")")
    }

    private static func session(timeout: TimeInterval) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        return URLSession(configuration: configuration)
    }

    /// Never throws: any failure falls back to the local rules (`offline = true`).
    @concurrent
    func check(image: UIImage, mode: CaptureMode, context: CheckContext) async -> CheckResult {
        let started = Date()
        guard let apiKey, let jpeg = Self.jpeg(image, mirrored: mode == .selfie, maxSide: QualityTuning.imageMaxSide) else {
            return CheckResult(verdict: LocalQualityRules.verdict(for: image, mode: mode), offline: true)
        }
        do {
            let verdict = try await askClaude(jpeg: jpeg, mode: mode, context: context, key: apiKey)
            print(String(format: "[Quality] %@ %@: ok=%@ problem=%@ (Claude, %.1f s) — \"%@\"", mode.rawValue, "\(context)",
                         verdict.ok ? "yes" : "no", verdict.problem ?? "-", Date().timeIntervalSince(started), verdict.action))
            return CheckResult(verdict: verdict, offline: false)
        } catch {
            print("[Quality] Claude unavailable (\(error)): local rules")
            return CheckResult(verdict: LocalQualityRules.verdict(for: image, mode: mode), offline: true)
        }
    }

    /// The first request with a new output schema compiles it (slow, then cached for 24 h):
    /// send a tiny text-only request early so the first real check stays inside the timeout.
    @concurrent
    func warmUp() async {
        guard let apiKey else { return }
        let content: [[String: Any]] = [["type": "text", "text": "Warm-up request with no image. Answer ok false, problem other, action \"Warm-up.\""]]
        do {
            _ = try await send(content: content, key: apiKey)
            print("[Quality] schema warmed up")
        } catch {
            print("[Quality] warm-up failed (\(error))")
        }
    }

    /// The holder's details read by Claude from the card photos. nil = no key, offline, or unreadable.
    /// Never logs the details.
    @concurrent
    func readCard(front: UIImage?, back: UIImage?) async -> IdentityData? {
        let images = [front, back].compactMap { $0 }.compactMap {
            Self.jpeg($0, mirrored: false, maxSide: QualityTuning.readingImageMaxSide)
        }
        guard let apiKey, !images.isEmpty else { return nil }
        let started = Date()
        var content: [[String: Any]] = images.map {
            ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": $0.base64EncodedString()]]
        }
        content.append(["type": "text", "text": CardReadingPrompt.task])
        do {
            let body = CardReadingPrompt.requestBody(model: QualityTuning.model, maxTokens: QualityTuning.maxTokens, content: content)
            let reading = try JSONDecoder().decode(CardReading.self, from: try await post(body, key: apiKey, session: readingSession))
            print(String(format: "[Identity] Claude read the card: readable=%@ (%.1f s)", reading.readable ? "yes" : "no",
                         Date().timeIntervalSince(started)))
            guard reading.readable else { return nil }
            let data = IdentityData(
                surname: reading.surname.uppercased(), givenNames: reading.given_names.uppercased(),
                documentNumber: reading.document_number.uppercased().filter { $0.isLetter || $0.isNumber },
                birthDate: CalendarDate(iso: reading.birth_date),
                sex: ["M", "F"].contains(reading.sex.uppercased()) ? reading.sex.uppercased() : "",
                nationality: reading.nationality.uppercased(),
                expiryDate: CalendarDate(iso: reading.expiry_date),
                source: .claude, verified: false)
            return data.isUsable ? data : nil
        } catch {
            print("[Identity] Claude couldn't read the card (\(error))")
            return nil
        }
    }

    // MARK: - Claude

    private func askClaude(jpeg: Data, mode: CaptureMode, context: CheckContext, key: String) async throws -> QualityVerdict {
        let content: [[String: Any]] = [
            ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]],
            ["type": "text", "text": QualityPrompt.task(mode: mode, context: context)],
        ]
        var verdict = try await send(content: content, key: key)
        // Keep the verdict consistent: a rejection always names a problem, an acceptance never does,
        // and there is always something to say. "none" in the schema means nil.
        if verdict.details.side == "none" { verdict.details.side = nil }
        let problem = verdict.problem == "none" ? nil : verdict.problem
        verdict.problem = verdict.ok ? nil : (problem ?? "other")
        let action = Self.limitWords(Self.cleanAction(verdict.action), to: 20)
        verdict.action = action.split(whereSeparator: \.isWhitespace).count < 3
            ? Spoken.verdictFallback(problem: verdict.problem, mode: mode)
            : action
        return verdict
    }

    private func send(content: [[String: Any]], key: String) async throws -> QualityVerdict {
        let body = QualityPrompt.requestBody(model: QualityTuning.model, maxTokens: QualityTuning.maxTokens, content: content)
        return try JSONDecoder().decode(QualityVerdict.self, from: try await post(body, key: key, session: session))
    }

    /// One Messages API call; returns the JSON text of the answer.
    private func post(_ body: [String: Any], key: String, session: URLSession) async throws -> Data {
        let model = QualityTuning.model
        var request = URLRequest(url: QualityTuning.endpoint, timeoutInterval: session.configuration.timeoutIntervalForRequest)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(QualityTuning.apiVersion, forHTTPHeaderField: "anthropic-version")
        if let beta = QualityPrompt.betaHeader(model: model) {
            request.setValue(beta, forHTTPHeaderField: "anthropic-beta")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let reason = (try? JSONDecoder().decode(APIError.self, from: data))?.error.type ?? "unknown"
            throw CheckError.http(status, reason)
        }
        let message = try JSONDecoder().decode(APIMessage.self, from: data)
        // A refusal (even after the fallback) may not match the schema: don't read it.
        guard message.stop_reason != "refusal" else { throw CheckError.refused }
        let text = message.content.filter { $0.type == "text" }.compactMap(\.text).joined()
        return Data(text.utf8)
    }

    private nonisolated struct APIMessage: Decodable {
        struct Block: Decodable {
            let type: String
            let text: String?
        }
        let content: [Block]
        let stop_reason: String?
    }

    private nonisolated struct APIError: Decodable {
        struct Body: Decodable { let type: String }
        let error: Body
    }

    private enum CheckError: Error {
        case http(Int, String)
        case refused
    }

    // MARK: - Helpers

    /// Reads `ANTHROPIC_API_KEY` from Secrets.plist in the bundle. Never logged.
    private static func loadKey(from bundle: Bundle) -> String? {
        guard let url = bundle.url(forResource: "Secrets", withExtension: "plist"),
              let values = NSDictionary(contentsOf: url) as? [String: Any],
              let key = (values["ANTHROPIC_API_KEY"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              key.hasPrefix("sk-ant-"), !key.contains("REPLACE_ME")
        else { return nil }
        return key
    }

    /// Longest side ≤ `maxSide`, JPEG. The selfie is mirrored, like a mirror, so Claude's
    /// left/right match the app's directions (see `QualityPrompt`). CoreGraphics + ImageIO only:
    /// UIKit drawing off the main thread forced syncs to main. Photos are video frames, already upright.
    private static func jpeg(_ image: UIImage, mirrored: Bool, maxSide: CGFloat) -> Data? {
        guard let source = image.cgImage else { return nil }
        let scale = min(1, maxSide / CGFloat(max(source.width, source.height)))
        let width = max(1, Int((CGFloat(source.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(source.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        if mirrored {
            context.translateBy(x: CGFloat(width), y: 0)
            context.scaleBy(x: -1, y: 1)
        }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let resized = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, resized,
                                   [kCGImageDestinationLossyCompressionQuality: QualityTuning.jpegQuality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// In testing, `action` sometimes came back empty or with JSON leftovers after the sentence
    /// ("…try again.','problem':'no", "…fits.eee", "…edge.'.trim()"): keep the clean sentences only.
    static func cleanAction(_ text: String) -> String {
        var clean = text
        for marker in ["','", "\",", "{", "}", "':", "\":", "'.", "\".", "\n"] {
            if let range = clean.range(of: marker) { clean = String(clean[..<range.lowerBound]) }
        }
        clean = clean.trimmingCharacters(in: CharacterSet(charactersIn: "'\",;:").union(.whitespacesAndNewlines))
        // A short fragment glued after the last full stop is junk, not a sentence.
        if let last = clean.lastIndex(where: { ".!?".contains($0) }), clean.index(after: last) < clean.endIndex {
            let tail = clean[clean.index(after: last)...].split(whereSeparator: \.isWhitespace)
            if tail.count < 3 { clean = String(clean[...last]) }
        }
        return clean
    }

    private static func limitWords(_ text: String, to count: Int) -> String {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count > count else { return text }
        return words.prefix(count).joined(separator: " ")
    }
}
