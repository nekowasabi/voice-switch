# Config at launch and reload

The user edits `config.json` by hand. The app starts with the same config it started with yesterday. A broken edit while the app runs keeps the previous settings. A config the code rejects at launch is told to the user: the menu app shows the alert 設定ファイルを読めません, and the CLI modes (`--check`, `--fire`, `--simulate`) print `fatal:` and exit 1. Formal check: [verify-config-launch](../../verify-config-launch/SKILL.md) (an input accepted by the previous commit is still accepted, and the failed-reload behavior). Its properties map to `RunsOnGoodConfig` in [../boundary/Boundary.tla](../boundary/Boundary.tla).

## Sub-features

- `CL1 rejected at launch.` A config the code rejects (here the safe config without `wakeWords`) makes `--check` log `fatal: DecodingError.keyNotFound` and exit 1 before any audio work. Driven (2026-11-29, run `cfg-proof`).
- `CL2 broken edit while running.` After the file is overwritten with invalid JSON, the next utterance logs `config reload failed, keeping previous: ...` and the run keeps its old wake word (`ConfigFile.reloadIfChanged`, checked once per utterance before transcription). Driven (2026-11-29, run `cfg-proof`).
- `CL3 alert in the menu app.` The same rejection in `VoiceSwitch.app` shows 設定ファイルを読めません. Not driven; see Gotchas.

## How to get to it (user POV)

- CL1: start the app (or `voice-switch --check`) with a `config.json` the code rejects, for example one that lost its `wakeWords` line.
- CL2: with the app running, save `config.json` with a typo (a missing bracket). Say the wake word. The app still answers to the old word. The log `~/Library/Logs/voice-switch.log` has `config reload failed, keeping previous`.
- CL3: launch the app with the same rejected file and read the alert.

## Driving it with verify.sh

Preconditions: `$V build` ran on the tree you prove and `$V doctor` exits 0. Neither command opens a microphone, Superwhisper, or the user's config.

- **CL1.** Run `VS_RUN_ID=<id> $V config-reject`. It writes the safe config minus `wakeWords` into the evidence folder and runs `VOICE_SWITCH_CONFIG=<that> voice-switch --check`. The output has `fatal: DecodingError.keyNotFound: Key 'wakeWords' not found`, `exit=1`, and `ok   rejected config stops --check with fatal: and exit 1`. Evidence: `<evidence>/<id>/config-reject/{config.json,stdout.txt,stderr.txt,exitcode.txt}`.
- **CL2.** Run `VS_RUN_ID=<id> $V config-reload` (about 30 s). It says `音声入力 [[slnc 9000]] 音声入力`, runs `--simulate` with `SIMULATE_REALTIME=1`, waits for the first `wake.marker`, deletes it, and overwrites `config.json` with `{ "wakeWords": [`. The output has two `heard: 音声入力  -> wake` lines with `config reload failed, keeping previous: DecodingError.dataCorrupted` between them, then `ok   log has config reload failed, keeping previous` and `ok   wake.marker re-created after the break: the old wake word still works`. The marker re-created after it was deleted is the proof that the second wake ran the old `command`. Evidence: `<evidence>/<id>/config-reload/` (`config.good.json` is the file before the break).
- Both return a non-zero status when their check line is `FAIL`. Never weaken them to a log-line check: `CL1` needs the exit code and `CL2` needs the marker.

## Gotchas

- CL3 is not driven. The alert comes from `AppDelegate` (`MacApp.swift`, the `fail("設定ファイルを読めません: ...")` call after `ConfigFile(path:)`). Reaching it means starting a menu-app instance, which opens the microphone and the status item next to the user's running VoiceSwitch.app. `--check` hits the same `ConfigFile(path:)` call, which is why it stands in for it.
- `--check` on a config the code accepts continues into the recognizer and the recordings, so use it only on a rejected input. `config-reject` stops it after 30 s and records `timeout` if the code ever accepts the file.
- The reload is read between utterances, so a break with no later utterance logs nothing. `config-reload` therefore needs the second wake word, and the 9 s gap leaves time to overwrite the file after the first marker.
- `reloadIfChanged` compares the modification time. Rewriting the same bytes within the filesystem's time resolution would not trigger it. The 9 s gap avoids that.
- Settings that are "read once at launch" (`microphones`, `ignoredMicrophones`) do not reload at all, so a broken edit cannot affect them.
