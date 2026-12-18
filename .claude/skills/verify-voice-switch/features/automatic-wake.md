# Automatic no-wake recording

With `dictation.noWakeWord.autoIdle` on, speech opens an automatic recording without a wake word. It ends on silence or a stop word. One ended on silence goes to history only; one ended by the stop word is handed off like a wake-word dictation. If the user says a wake word while an automatic recording is open, the automatic recording is discarded and a normal wake-word dictation takes over.

## Sub-features

- `AW1` idle speech without a wake word opens `dictation session: automatic rule=auto_b`.
- `AW2` a wake word spoken during an automatic recording replaces it with a wake-word dictation.
- `AW3` the automatic recording does not arm the Superwhisper hotkeys (Escape stays with the foreground app).
- `AW4` speech while the user is typing or moving the mouse also opens `automatic rule=auto_b` with `inputIdleSeconds` below 1. `NoWakePolicy.OnSpeech` only records the idle time; it no longer gates the start. Not driven on Windows.
- `AW5` the recording starts at the phrase head. `DictationRuntime.cs` no longer cuts at `analysisStore.Next - idle*Rate`; the handoff WAV duration is close to the spoken phrase.
- `AW6` the recording is handed to Superwhisper while operating, the same as an idle one, and the foreground window returns to the app that was in front.

## How to get to it (user POV)

- Turn on `autoIdle` in `config.json`, then speak.

## Driving it with verify.sh

Preconditions: baseline from the index. Write a config variant with `"autoIdle": true` (for example `sed 's/"autoIdle": false/"autoIdle": true/' config.example.windows.json > <scratchpad>/auto.json`). Typing during the run only changes `inputIdleSeconds`.

- `AW2`: `$V wav natural-one-breath-clean <scratchpad>/auto.json`. Expect `dictation session: automatic rule=auto_b` → `recognition: complete ... leadingWake=True ... rule=auto_b` → `dictation session: automatic replaced by wake word` → `body-start` (range starts after the wake word) → one `handoff`, `handoff_wavs=1`.
- `AW1`: needs a fixture with speech but no wake word. None ships yet. Add one to `tests/windows/compose-fixtures.ps1`, then expect `automatic rule=auto_b` → `handoff ... reason=Silence` with no `replaced` line.
- `AW4` to `AW6`: need busy input on the Windows desktop during `$V wav`. No helper ships yet. The Windows equivalent of the Mac `busy-input.swift` is a PowerShell loop that calls `SetCursorPos` to the current position (or `SendInput` with `MOUSEEVENTF_MOVE` and dx=dy=0) every 200 ms and logs `GetForegroundWindow` changes. Add it beside `run-wav.ps1`, then expect `automatic rule=auto_b inputIdleSeconds=0.<n>`, one handoff WAV of about the phrase length. `--output-dir` replaces Superwhisper, so the focus return of AW6 needs a live tray run.
- Gates before handoff (minHandoffMs, Silero, recognizer agreement) and the stop-word paste: see [automatic-gates.md](./automatic-gates.md).
- `AW3`: not provable with this harness. The hotkey hook needs a real dictation window and keyboard input. Report it as not verified and cite the absence of `hotkey: keyboard hook installed` after `automatic` in a live tray log as the closest evidence.

## Gotchas

- `inputIdleSeconds` is the real Windows desktop idle time. It is only logged (`inputIdleSeconds=` on the `automatic` line) and does not stop `autoIdle`.
- With a `noWakeWord` switch on, handoff lines say `details suppressed`. Prove the source by the session lines, not the handoff message.
- `--output-dir` replaces Superwhisper, so the automatic transcription path (mode `superwhisperMode`, history only) is not exercised here.
