import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Synthetic test frames (576×1024 portrait, like the app's 1024 px JPEGs). Clearly fake "SPECIMEN" card.
func render(_ draw: (CGContext, CGFloat, CGFloat) -> Void) -> Data {
    let w = 576, h = 1024
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    draw(ctx, CGFloat(w), CGFloat(h))
    let data = NSMutableData()
    let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    CGImageDestinationFinalize(dest)
    return data as Data
}

func text(_ ctx: CGContext, _ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, mono: Bool = false) {
    let font = CTFontCreateWithName((mono ? "Courier-Bold" : "Helvetica-Bold") as CFString, size, nil)
    let attr = NSAttributedString(string: s, attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0.1, green: 0.1, blue: 0.15, alpha: 1)])
    ctx.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
}

/// Card centred at (cx, cy) (top-left normalized), width = fraction of frame width. CG origin is bottom-left.
func card(cx: CGFloat = 0.5, cy: CGFloat = 0.5, width: CGFloat = 0.7, back: Bool = false,
          finger: Bool = false, glare: Bool = false) -> Data {
    render { ctx, W, H in
        ctx.setFillColor(CGColor(red: 0.22, green: 0.16, blue: 0.12, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        let cw = width * W, ch = cw / 1.586
        let r = CGRect(x: cx * W - cw / 2, y: H - cy * H - ch / 2, width: cw, height: ch)
        ctx.setFillColor(CGColor(red: 0.86, green: 0.88, blue: 0.9, alpha: 1))
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 12, cornerHeight: 12, transform: nil)); ctx.fillPath()
        if back {
            for (i, l) in ["C<ITASPECIMEN0<<<<<<<<<<<<<<<", "0001017M3001019ITA<<<<<<<<<<<", "SPECIMEN<<TEST<<<<<<<<<<<<<<<"].enumerated() {
                text(ctx, l, r.minX + 10, r.minY + ch * (0.30 - CGFloat(i) * 0.11), ch * 0.075, mono: true)
            }
            text(ctx, "SPECIMEN - TEST CARD", r.minX + 14, r.maxY - ch * 0.2, ch * 0.08)
        } else {
            ctx.setFillColor(CGColor(red: 0.55, green: 0.55, blue: 0.6, alpha: 1))
            ctx.fill(CGRect(x: r.minX + cw * 0.05, y: r.minY + ch * 0.12, width: cw * 0.28, height: ch * 0.62))
            text(ctx, "SPECIMEN IDENTITY CARD", r.minX + cw * 0.05, r.maxY - ch * 0.16, ch * 0.08)
            text(ctx, "SURNAME  TEST", r.minX + cw * 0.38, r.maxY - ch * 0.36, ch * 0.07)
            text(ctx, "NAME  SPECIMEN", r.minX + cw * 0.38, r.maxY - ch * 0.50, ch * 0.07)
            text(ctx, "No. CA00000AA", r.minX + cw * 0.38, r.maxY - ch * 0.64, ch * 0.07)
            text(ctx, "EXPIRY 01.01.2030", r.minX + cw * 0.38, r.maxY - ch * 0.78, ch * 0.07)
        }
        if glare {
            let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [CGColor(red: 1, green: 1, blue: 1, alpha: 1), CGColor(red: 1, green: 1, blue: 1, alpha: 0)] as CFArray,
                               locations: [0.35, 1])!
            let c = CGPoint(x: r.minX + cw * 0.62, y: r.midY)
            ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: ch * 0.45, options: [])
        }
        if finger {
            ctx.setFillColor(CGColor(red: 0.87, green: 0.68, blue: 0.56, alpha: 1))
            ctx.addPath(CGPath(roundedRect: CGRect(x: r.maxX - cw * 0.22, y: r.minY - ch * 0.35, width: cw * 0.16, height: ch * 0.95),
                               cornerWidth: cw * 0.08, cornerHeight: cw * 0.08, transform: nil))
            ctx.fillPath()
        }
    }
}

let images: [(name: String, mode: CaptureMode, data: Data, expect: String)] = [
    ("selfie-no-face", .selfie, render { ctx, W, H in
        ctx.setFillColor(CGColor(gray: 0.55, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H)) }, "ok=no no_face"),
    ("card-front", .document, card(), "front"),
    ("card-back", .document, card(back: true), "back"),
    ("card-finger", .document, card(finger: true), "ok=no card_covered"),
    ("card-glare", .document, card(glare: true), "ok=no glare"),
    ("card-cut", .document, card(cx: 0.78, width: 0.7), "ok=no corners_cut_off"),
    ("card-small", .document, card(width: 0.3), "small (lower the phone)"),
]

// Key from the app's Secrets.plist; never printed.
let plist = CommandLine.arguments[1]
let key = (NSDictionary(contentsOfFile: plist)?["ANTHROPIC_API_KEY"] as? String) ?? ""
guard key.hasPrefix("sk-ant-") else { print("no key"); exit(1) }

func check(model: String, content: [[String: Any]]) async -> (Double, String) {
    var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!, timeoutInterval: 30)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "content-type")
    request.setValue(key, forHTTPHeaderField: "x-api-key")
    request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
    if let beta = QualityPrompt.betaHeader(model: model) { request.setValue(beta, forHTTPHeaderField: "anthropic-beta") }
    request.httpBody = try! JSONSerialization.data(withJSONObject: QualityPrompt.requestBody(model: model, maxTokens: 2048, content: content))
    let start = Date()
    do {
        let (data, response) = try await URLSession.shared.data(for: request)
        let seconds = Date().timeIntervalSince(start)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let err = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? [String: Any]
            return (seconds, "HTTP \(status) \(err?["type"] ?? "") \(err?["message"] ?? "")")
        }
        let stop = json["stop_reason"] as? String ?? "?"
        let text = (json["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        guard let v = try? JSONDecoder().decode(QualityVerdict.self, from: Data(text.utf8)) else { return (seconds, "undecodable (stop \(stop))") }
        return (seconds, "ok=\(v.ok ? "yes" : "no") \(v.problem ?? "-") side=\(v.details.side ?? "-") | \(v.action)")
    } catch {
        return (Date().timeIntervalSince(start), "error \(error.localizedDescription)")
    }
}

let models = CommandLine.arguments.dropFirst(2)
for model in models {
    let (warm, warmResult) = await check(model: model, content: [["type": "text", "text": "Warm-up request with no image. Answer ok false, problem other, action \"Warm-up.\""]])
    print(String(format: "\n=== %@  (warm-up %.1f s: %@)", model, warm, warmResult.prefix(40) as CVarArg))
    var times: [Double] = []
    for image in images {
        let content: [[String: Any]] = [
            ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": image.data.base64EncodedString()]],
            ["type": "text", "text": QualityPrompt.task(mode: image.mode, context: .captured)],
        ]
        let (seconds, result) = await check(model: model, content: content)
        times.append(seconds)
        print(String(format: "%-15@ %4.1f s  %@   [atteso: %@]", image.name, seconds, result, image.expect))
    }
    let sorted = times.sorted()
    print(String(format: "mediana %.1f s, max %.1f s", sorted[sorted.count / 2], sorted.last ?? 0))
}
