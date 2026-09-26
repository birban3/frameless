import Foundation
import UIKit

/// Why a photo is being checked.
nonisolated enum CheckContext: Sendable {
    /// A photo that was just taken: accept it or retake it.
    case captured
    /// A live frame after a long wait without `ready`: what's in the way, and what to do.
    case stuck
}

/// A verdict and where it came from.
nonisolated struct CheckResult: Sendable {
    var verdict: QualityVerdict
    /// true = Claude didn't answer (no key, no network, timeout, error, refusal): local rules decided.
    var offline: Bool
}

// MARK: - Tuning

nonisolated enum QualityTuning {
    /// Claude model with vision. Low effort keeps the answer well inside the timeout.
    static let model = "claude-opus-5"
    static let effort = "low"
    /// Seconds before giving up on Claude and using the local rules.
    static let timeout: TimeInterval = 8
    /// Room for adaptive thinking plus the short JSON answer.
    static let maxTokens = 2048
    /// Longest side of the image sent to Claude, and its JPEG quality.
    static let imageMaxSide: CGFloat = 1024
    static let jpegQuality: CGFloat = 0.8

    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let apiVersion = "2023-06-01"
    /// A request declined by Claude's safety classifiers is re-run server-side on the recommended fallback model.
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    /// `problem` codes Claude can return.
    static let problems = [
        "no_face", "multiple_faces", "face_cut_off", "face_too_small", "face_covered", "face_turned", "eyes_closed",
        "no_card", "corners_cut_off", "card_covered", "glare", "text_unreadable",
        "too_dark", "too_bright", "blurry", "possible_recapture", "other",
    ]
}

// MARK: - Checker

/// Checks photos with Claude; when Claude can't answer, the local rules decide.
nonisolated final class QualityChecker: Sendable {
    private let apiKey: String?
    private let session: URLSession

    init(bundle: Bundle = .main) {
        apiKey = Self.loadKey(from: bundle)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = QualityTuning.timeout
        configuration.timeoutIntervalForResource = QualityTuning.timeout
        session = URLSession(configuration: configuration)
        print("[Quality] API key \(apiKey == nil ? "missing: local rules only" : "found")")
    }

    /// Never throws: any failure falls back to the local rules (`offline = true`).
    @concurrent
    func check(image: UIImage, mode: CaptureMode, context: CheckContext) async -> CheckResult {
        let started = Date()
        guard let apiKey, let jpeg = Self.jpeg(image, mirrored: mode == .selfie) else {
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

    // MARK: - Claude

    private func askClaude(jpeg: Data, mode: CaptureMode, context: CheckContext, key: String) async throws -> QualityVerdict {
        let content: [[String: Any]] = [
            ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]],
            ["type": "text", "text": QualityPrompt.task(mode: mode, context: context)],
        ]
        var verdict = try await send(content: content, key: key)
        // Keep the verdict consistent: a rejection always names a problem, an acceptance never does,
        // and there is always something to say.
        verdict.problem = verdict.ok ? nil : (verdict.problem ?? "other")
        let action = Self.limitWords(verdict.action.trimmingCharacters(in: .whitespacesAndNewlines), to: 20)
        verdict.action = action.isEmpty ? Spoken.verdictFallback(problem: verdict.problem, mode: mode) : action
        return verdict
    }

    private func send(content: [[String: Any]], key: String) async throws -> QualityVerdict {
        let body: [String: Any] = [
            "model": QualityTuning.model,
            "max_tokens": QualityTuning.maxTokens,
            "fallbacks": "default",
            "output_config": [
                "effort": QualityTuning.effort,
                "format": ["type": "json_schema", "schema": QualityPrompt.schema],
            ],
            "system": QualityPrompt.system,
            "messages": [["role": "user", "content": content]],
        ]
        var request = URLRequest(url: QualityTuning.endpoint, timeoutInterval: QualityTuning.timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(QualityTuning.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue(QualityTuning.fallbackBeta, forHTTPHeaderField: "anthropic-beta")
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
        return try JSONDecoder().decode(QualityVerdict.self, from: Data(text.utf8))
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

    /// Longest side ≤ `imageMaxSide`, JPEG. The selfie is mirrored, like a mirror, so Claude's
    /// left/right match the app's directions (see `QualityPrompt`).
    private static func jpeg(_ image: UIImage, mirrored: Bool) -> Data? {
        let scale = min(1, QualityTuning.imageMaxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { context in
            if mirrored {
                context.cgContext.translateBy(x: size.width, y: 0)
                context.cgContext.scaleBy(x: -1, y: 1)
            }
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return resized.jpegData(compressionQuality: QualityTuning.jpegQuality)
    }

    private static func limitWords(_ text: String, to count: Int) -> String {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard words.count > count else { return text }
        return words.prefix(count).joined(separator: " ")
    }
}
