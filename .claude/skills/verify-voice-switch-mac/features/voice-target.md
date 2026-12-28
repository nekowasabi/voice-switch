# Type into a chosen window by voice

An action with a `target` (`macOS.actions[].target`) types what the user says into one registered input field, even when its window is behind others. 「開発用のチャットに、修正を確認しましたと入力して」 leaves a draft. Ending with 「送信」 also presses the configured send key once. When anything is uncertain, nothing is typed or sent, and the recognized text stays in history. The user guide is [docs/voice-control.md](../../../../docs/voice-control.md).

## Sub-features

- `VT1 draft.` The body goes into the empty field, nothing is sent, and the HUD shows the green check (`delivery: done`).
- `VT2 send.` After 「送信」 the app reads the field back, and presses `sendKey` once only when the text matches and the field has focus.
- `VT3 refusal.` A missing or duplicate window or field, a secure, disabled or filled field, a question, a withdrawal inside an unquoted body, a second destination, an unverified speaker, unverified playback, or a recording cut at `maxSeconds` types nothing. The HUD shows the red cross and history keeps the text, except for an unverified speaker, whose recording is not transcribed. 「送らないで」 after the instruction is not a refusal: it leaves the draft (VT1).
- `VT4 once.` The same recording never types or sends twice, and it never appears in the 依頼 window.

## How to get to it (user POV)

- Copy the `target` block from `config.example.macos-target.json`, fill in the app's bundle ID, window title and field identifier, and restart the app.
- Say the action's wake word and the sentence, or press its `shortcut` and say only the sentence. End with the stop word or a pause.

## Driving it with verify.sh

`verify.sh` has no drive for it: `--simulate` would need a second app to receive the text. Use these, from the repo root.

- **Simulated field (VT1 to VT4).** `mise exec -- sh tests/macos/VoiceTarget/run.sh` (`tests/check.sh` runs it; without `mise exec`, macOS's own `python3` can pick another SDK and the build stops with `cannot load module 'VoiceSwitchCore' built with SDK`) calls the real `deliverVoiceTarget` with a fake field and counts writes and key presses.
- **Real field (VT1, VT3, VT4).** `sh tests/voice-control/ax/run.sh` builds a disposable receiver app and fills its field through the Accessibility API. Nothing comes to the front. `PASS 重複・セキュア欄・…` and exit 0 prove it. Exit 77 means the screen was locked, Accessibility was not granted, or secure input was on: only the refusal and the history copy were checked.
- **Real send key (VT2).** `sh tests/voice-control/ax/run.sh --send` brings the receiver to the front and presses ⌘Return. Ask the user first.
- **Order of events.** `python3 tests/voice-control/check.py` model-checks `TargetDelivery`, `TargetPreparation` and `TargetPlayback`.

## Gotchas

- No drive here goes from speech through the app into a real field. Say so in the report.
- A pass proves the field held the text and the key was posted, not that the receiving service accepted the message.
- The log has no line with the spoken text for these actions. `dictation dropped: target speaker not verified` is the only refusal with its own line.
