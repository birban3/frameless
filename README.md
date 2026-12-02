# Frameless

Accessible selfie and identity-document capture for blind and low-vision users.

Frameless is an early-stage native iOS prototype that uses spoken guidance and haptic feedback to help users frame a selfie and both sides of an identity card. Apple Vision supports on-device capture analysis; an optional Claude integration checks image quality and can help read document fields.

## Recognition

**Winner, Track 1 — “When the Interface Goes Silent”, BAINSA Accessibility Hackathon (September 2026).** Anthropic and Generali were partners of the event.

See [recognition and sources](docs/RECOGNITION.md) for the team’s public account and event context. Event partnership does not imply product certification or endorsement.

## Demo

- [Watch the third-person demo](Frameless%20%7C%20Winning%20project%20for%20BAINSA%20Hackathon%20%7C%20sponsored%20by%20GENERALI%20%26%20Anthropic/View%20in%20third%20person.mp4)
- [Read the project overview](Frameless%20%7C%20Winning%20project%20for%20BAINSA%20Hackathon%20%7C%20sponsored%20by%20GENERALI%20%26%20Anthropic/Team%2027%20%20Overview.pdf)

These are hackathon materials, not evidence of production deployment or a completed accessibility study.

## What the prototype does

1. Guides selfie capture with short spoken prompts and haptic feedback.
2. Guides capture of the front and back of an identity card.
3. Reads TD1 machine-readable-zone (MRZ) data locally and checks its check digits; Claude can provide a fallback reading when configured.
4. Asks the user to confirm the extracted details by voice or with accessible buttons.
5. Saves the confirmed details and captured images in the app’s local storage.

VoiceOver interactions, capture recovery and real-device behavior are priorities for further validation. This is a capture-assistance prototype, not a certified identity-verification, document-authentication, face-matching or liveness service. MRZ check digits help detect transcription errors; they do not prove a document is authentic.

## Run locally

You need a Mac with a recent Xcode/Swift toolchain and an iPhone running iOS 17 or later. The source uses modern concurrency features including `@concurrent`; use a toolchain that supports them. There are no external package dependencies.

```sh
git clone https://github.com/birban3/frameless.git
cd frameless
open Frameless.xcodeproj
```

1. Select the `Frameless` scheme and your iPhone as the destination.
2. Set your own development team and, if necessary, a unique bundle identifier in Xcode. Keep personal signing changes out of contributions.
3. Build and run. Allow camera access; microphone and speech recognition permissions enable spoken confirmation.
4. Start without an API key to exercise local quality rules. Use synthetic test documents during development.

The simulator is useful for UI exploration, but does not validate camera framing, physical haptics or the full real-device experience.

### Optional Claude integration

Copy `Frameless/QualityCheck/Secrets.example.plist` to `Frameless/QualityCheck/Secrets.plist`, then set `ANTHROPIC_API_KEY` locally. The destination is ignored by Git. Never commit or share the key.

The configured model, request options and timeouts live in `QualityCheck/QualityChecker.swift` and the prompt files. Check that the selected model and request features are available to your API account. API access and usage are separate from this repository.

With a key configured, captured images are sent to Anthropic’s Messages API for quality checks, and document images may be sent for fallback field extraction. Without a usable key, or when a quality request fails, local rules provide the quality verdict. A key bundled into an app is appropriate only for a personal development build: do not distribute a build containing your key.

## Data handling and limitations

- Local capture analysis uses Apple Vision; spoken yes/no recognition requests on-device processing.
- Confirmed records and images are written under Application Support with complete file protection and excluded from backups.
- Local storage does **not** mean all processing stays on the device when Claude is enabled.
- Review consent, retention, deletion, logging and credential handling before any external pilot. No production security or compliance certification is claimed.
- No completed study demonstrating usability or accuracy with blind users is documented here yet.

## Project map

| Directory | Purpose |
| --- | --- |
| `Frameless/App` | Flow, screens and user-facing strings |
| `Frameless/Capture` | Camera, Vision analysis and card rectification |
| `Frameless/Guidance` | Speech and haptic guidance |
| `Frameless/Identity` | MRZ parsing, confirmation and local storage |
| `Frameless/QualityCheck` | Claude requests and local quality rules |
| `lab/modelbench` | Separate image-check model comparison tool |

## Development and contributions

See the [roadmap](ROADMAP.md) and [contribution guide](CONTRIBUTING.md). Planned work is explicitly separate from implemented functionality.

## License

The source code and developer documentation are licensed under the [MIT License](LICENSE), copyright © 2026 Giorgio Longo.

Demo videos, presentation slides/PDFs, third-party marks and personal likenesses are excluded from this license. Their presence in this repository does not grant permission to reuse them.
