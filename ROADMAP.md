# Roadmap

This is a proposed six-month development plan from the start of the next development cycle, not a list of completed commitments or funded partnerships.

## Months 1–2: reproducibility and reliability

- [ ] Publish a reproducible build guide and record the tested Xcode/iOS versions.
- [ ] Add automated tests for MRZ check digits, malformed input and fallback selection using synthetic fixtures.
- [ ] Test absent permissions, network failures, timeouts and unreadable cards.
- [ ] Document data flows and design explicit consent, retention and deletion controls before external pilots.

## Months 3–4: accessibility validation

- [ ] Recruit blind and low-vision participants with informed consent; no partner participation is assumed.
- [ ] Define a test protocol covering independent task completion, retries, assistance required and confusing prompts.
- [ ] Test VoiceOver focus, interruption of speech, yes/no confirmation and recovery from failed capture on real devices.
- [ ] Publish anonymized findings and limitations; do not publish personal documents, images or identifying session records.

## Months 5–6: contributor readiness

- [ ] Address the highest-impact findings from testing.
- [ ] Add architecture notes and small, reproducible contributor issues.
- [ ] Prepare a tagged prototype release with known limitations and a tested compatibility matrix.
- [ ] Document reusable lessons for accessible camera capture and measure progress against the initial usability protocol.

## Success measures

Track build reproducibility, automated test coverage of critical parsing/fallback paths, and participant task-completion and recovery results. Set numerical usability targets after a baseline study rather than inventing performance claims now.
