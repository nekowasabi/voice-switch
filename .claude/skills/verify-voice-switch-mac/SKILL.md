---
name: verify-voice-switch-mac
description: Drive the real macOS voice-switch binary with synthetic Japanese speech through its --simulate mode and keep the runtime log plus command side effects as proof. Use when a change to the Mac listener (wake word, stop word, normalization, early wake, dictation, automatic no-wake sessions, action HUD latency) must be shown working or measured in the built Swift binary, not just in parity checks. The Windows exe has its own skill, verify-voice-switch.
---

# verify-voice-switch-mac

The primary surface is the menu bar app `VoiceSwitch.app` (`Sources/voice-switch`). It listens to the microphone, recognizes with Apple Speech, and either runs `command` or hands a recording to Superwhisper. The same binary has a `--simulate <audio>` mode. That mode feeds an audio file through the real `Listener` (segmenter, recognizer, wake/stop matching, dictation state machine) without opening the microphone, and logs to stdout. The config comes from `VOICE_SWITCH_CONFIG`.

Out of scope here are the menu bar UI and the hotkeys (F9 to F11, Ctrl+Shift+F8). The microphone device path is covered only by [features/mic-switch.md](features/mic-switch.md), which drives the installed app through `mic-switch.sh` in this folder (`VS_RUN_ID=<id> .claude/skills/verify-voice-switch-mac/mic-switch.sh [device title ...]`). The Windows exe is covered by `verify-voice-switch`.

`verify.sh` in this folder wraps every step. Run it by absolute path.

```sh
V=.claude/skills/verify-voice-switch-mac/verify.sh   # from the repo root; verify.sh finds the repo from its own path
```

## Launch

```sh
$V build                                   # swift build -c release into ~/Library/Caches/voice-switch-verify/build (about 20 s warm)
$V say <fixture> "<Japanese text>"         # Kyoko speech into .../fixtures/<fixture>.aiff; [[slnc 800]] inserts 800 ms of silence
```

There is no long-lived server. Each `$V run` starts one `--simulate` process. The process holds for 40 s and then exits by itself. Ready means `$V doctor` passes.

Never use `make` for verification. It installs into `~/Applications`, quits the user's running VoiceSwitch.app, and relaunches it on the live microphone. `$V build` uses its own build path and touches none of that.

Override the root with `VS_VERIFY_ROOT=<dir>`.

## Doctor

```sh
$V doctor
```

It checks that the binary exists, that the Japanese voice `Kyoko` is installed, and that `--vad-selftest` exits 0. The self-test also fails when the bundled Silero model is missing or when neither speech.cpp's `speech` nor the Whisper model (`~/Library/Application Support/voice-switch/models/ggml-large-v3-turbo-q5_0.bin`) is installed. `make model` downloads the Whisper model (550 MB) without installing the app. The FAIL line quotes the self-test's reason. Doctor also prints the commit and dirty-file count of the build next to the repo's current values. If they differ from what you are proving, rebuild. It also warns about runs that never finished.

## Drive

```sh
VS_RUN_ID=<name> $V run <fixture> [config.json]
```

- `config.json` defaults to `config.safe.json` in this folder. It has no `dictation` key, so nothing reaches Superwhisper. `command` and `stopCommand` only `touch` a marker file in the evidence folder (`__EVIDENCE__` is replaced with that folder).
- To prove a config-dependent feature, write a variant into your scratchpad and pass it. It is copied into the evidence folder.
- `VS_BUSY_INPUT=1` simulates a user who keeps operating the Mac. It runs `swift busy-input.swift 45` beside the process, which posts an in-place mouse move every 200 ms (nothing is typed, the cursor stays put) and logs every frontmost-app change into `busy-input.txt`. Use it with `SIMULATE_REALTIME=1` so audio time matches wall time.
- A config with a `dictation` key drives the user's real Superwhisper. It writes a WAV, runs `open -a superwhisper`, may switch Superwhisper modes, and may paste into the frontmost app. Wake-word dictations and automatic recordings ended by the stop word paste. Tell the user before running one.
- To run automatic sessions without Superwhisper, set `dictation.superwhisperMode` to a mode that does not exist (e.g. `vs-verify-missing`). The handoff then returns before `open`, and the recording goes to local history (`dictation recognition: complete id=<n> rule=auto_b`). This does not help wake-word dictations or stop-word endings. They hand off without a mode check and still open Superwhisper.

HUD glyphs have their own drive, `VS_RUN_ID=<name> $V hud`. It runs `voice-switch --hud-labels <evidence>/hud`, which shows every HUD glyph on the real `HUD` class and checks it, then compares the Mac and Windows glyph names. `hud-names.sh <out dir>` in this folder is only that comparison, from the sources, and `tests/check.sh` runs it. See [features/hud-labels.md](features/hud-labels.md).

Config launch and reload have two drives (see [features/config-launch.md](features/config-launch.md)). `VS_RUN_ID=<name> $V config-reject` runs `--check` on a config the code rejects and must see `fatal:` and exit 1. `VS_RUN_ID=<name> $V config-reload` overwrites the config with broken JSON between two wake words of a `--simulate` run and must see `config reload failed, keeping previous` and a second `wake.marker`.

Action HUD latency has its own drive. `$V latency log` reads the real app's log (read-only) and splits each action launch into HAL tail, hangover, and STT. `VS_RUN_ID=<name> $V latency sim [word]` runs the lone word through `--simulate` at several `hangoverMs` and writes `latency.tsv`. See [features/action-hud-latency.md](features/action-hud-latency.md).

The `run` command prints the exit code, the evidence folder, any marker files, and the `heard` / `dictation` / `phase` / `whisper` lines (the last covers `whisper: ready` and `superwhisper mode:`). The fixture text and expected lines for each feature are in [features/README.md](features/README.md).

## Triage (依頼) drive

```sh
VS_BIN=<voice-switch binary> python3 .claude/skills/verify-voice-switch-mac/triage.py [unsure heavy sure restart failed destinations disabled gates]
```

It runs the binary as `--simulate - --triage-fixture <fixture.json>`. The binary accepts a fixture only with an isolated `HOME` (not the account's home) and `VOICE_SWITCH_CONFIG` set, so a fixture never reaches the user's files and `config.json` alone cannot switch Jev off. The fixture's `dictations` go straight into `DictationHistory` (no audio, no Superwhisper), its `answers` and `verification` stand in for Jev, and its `action` presses 送る or 取消 right after classification, or `switch` picks another candidate in まもなく送る; `routeIndex` names the candidate (送る with it is [<name> に送る]). The script removes `TYPESAFE_API_KEY` and `JEV_API_KEY` from the environment and points `journalDir` and every route into the evidence folder. Routes are shell commands that append `start <text>` to `starts.txt` when they begin and the text to `sent.txt` when they end, so a pass counts side effects, not log lines.

| Scenario | What a PASS shows |
|---|---|
| `unsure` | an unsure answer files the request in 確認が要るもの (`exception` line); no route starts |
| `heavy` | a heavy route whose extra check answers 0.4 logs `verify look_up 0.4` and becomes an exception; no route starts |
| `sure` | after 5 requests sent with 送る (warm-up rule) and a 61 s wait (repeat rule), a sure request logs `pending`, then `sending` 2 s later, and its route starts exactly once; then a request cancelled while pending stays at `pending, dismissed` and never starts |
| `restart` | SIGKILL right after `sending` for a 20 s route; the relaunch logs `restored unknown`, sends nothing, and after the route ends `starts.txt` still has one line |
| `failed` | the route is the real `scripts/memo-inbox-add`, warmed up like `sure` into a writable inbox and then pointed at an inbox whose folder is a file; the grace send logs `failed self_task command exit 1`, the last `proposals.jsonl` stage is `failed` with that `failureReason`, and a relaunch with the inbox writable starts nothing |
| `destinations` | `delegate` has three candidates A (default, grace 2 s), B (grace 5 s) and C, each appending to its own file. (g) 送る with candidate 1 on 確認が要るもの reaches B only and `proposals.jsonl` keeps `routeIndex` 1 and B's `name`. (h) a sure request pending for A is switched to B: a second `pending` line 3 s later, then one `sending`, B only. (f) a sure request nobody touches reaches A only (B's request 10 s earlier is no repeat for A). (i) SIGKILL right after a switch to B; the relaunch sends once, to B only. (j) a switch to C, never sent to, logs `exception 送り先の最初の5件` and sends nothing |
| `disabled` | `triage.enabled: false` logs no `triage` line and writes no `proposals.jsonl` |

The last line compares the user's real `proposals.jsonl`, triage cache, changelogmemo and memo inbox before and after, and looks for the test texts in today's real journals. Evidence is under `$VS_VERIFY_ROOT/evidence/triage-<time>/<scenario>/` (`runN-stdout.txt`, `home/`, `starts.txt`, `sent.txt`). It takes about 8 min (`destinations` alone about 3 min). The window itself is out of reach here (including the kind and destination buttons and their number keys, 178abcf); `verify-triage-execution` check item 1 lists the steps on the real app.

## Formal checks and the state machine

[features/README.md](features/README.md) has a "Formal check" column that names, for each feature, the `verify-*` skill that model-checks or exhaustively checks its ordering or inputs. Run that skill for the order of events and this skill for what the built binary does. `boundary/` holds a state machine of one utterance crossing config, Superwhisper, the journal, the tmux pane, triage and send; read its results with the `/statechart` skill. Its rule `DeliveredNotListed` is adopted and the wake path holds it since #99; `tests/macos/PaneTriage/run.sh` in `tests/check.sh` is its regression check. `mise exec -- sh .claude/skills/verify-voice-switch-mac/boundary/check.sh` checks the model (it needs Java) and `boundary/break.sh`, run the same way, checks that it still fails when a delivered text is journaled as history. [features/pane-triage.md](features/pane-triage.md) is the runtime journey for it, expected to pass, and says what blocks driving it on the real app here.

## Evidence

Each run leaves `~/Library/Caches/voice-switch-verify/evidence/<run>/<fixture>/`.

| File | Contents |
|---|---|
| `config.json` | the exact config the run used |
| `input.aiff` | the audio that was fed |
| `stdout.txt` | the full runtime log (`heard:`, `dictation recognition: complete id=<n> rule=`, `dictation session:`, `phase:`) |
| `wake.marker`, `stop.marker` | present only when `command` / `stopCommand` actually ran |
| `exitcode.txt`, `pid.txt`, `stderr.txt` | process outcome |

Proof standards:

- Drive the built binary through `--simulate`. A parity check or a standalone `normalize` call shows a function, not app behavior.
- Quote the log lines in order, including the `heard:` text the recognizer produced. The recognizer decides the spelling (it returns `st` for Kyoko's エスティー but `ST` for a live voice), so a synthetic pass does not prove every spelling. Say which spelling the run exercised.
- Check the side effect. A wake proof needs `wake.marker`, not just a `-> wake` log line.
- `--simulate` uses the real keyboard and mouse idle time (`inputIdleSeconds`). Automatic sessions depend on it, so do not type during those runs.
- It shows a HUD window on screen and does not write to `~/Library/Logs/voice-switch.log`.

## Cleanup

```sh
$V cleanup
```

It kills a recorded PID only when its run never wrote `exitcode.txt` and that PID is still this skill's `--simulate` binary. Then it deletes the build folder. Evidence and fixtures are kept. Delete `~/Library/Caches/voice-switch-verify/evidence/<run>` yourself when it is no longer needed.

## Isolation

Runs never open the microphone and do not share config with the user's app. Two runs can go in parallel. With the safe config the only shared thing is the Apple Speech recognizer. With a `dictation` config, Superwhisper, its mode, and the local mode-owner lock in `~/Library/Application Support/voice-switch` are shared with the user's running app. Do not run those in parallel or while the user is dictating.
