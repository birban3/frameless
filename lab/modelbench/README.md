# Model comparison for the photo check

Sends the same 7 synthetic test images (fake "SPECIMEN" card, gray selfie) to several Claude models,
with exactly the app's request (`QualityPrompt.requestBody`), and prints time and verdict per image.

```bash
cd Frameless
xcrun swiftc -O -default-isolation MainActor Contracts.swift QualityCheck/QualityPrompt.swift ../lab/modelbench/main.swift -o /tmp/bench
/tmp/bench QualityCheck/Secrets.plist claude-opus-5 claude-sonnet-5 claude-haiku-4-5
```

Result (26 Sep, plain-enum schema): claude-opus-5 low effort 2.6–3.8 s, all verdicts right;
claude-sonnet-5 2.6–3.1 s, mixed-up directions; claude-haiku-4-5 1.4–3.0 s, wrong directions and
false `possible_recapture` on synthetic cards. The app uses claude-opus-5 (`QualityTuning.model`).
