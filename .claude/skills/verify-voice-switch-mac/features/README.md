# voice-switch (macOS) verification map

This directory is the maintained source for verifying what a Mac user of voice-switch experiences. Read the index, then use the matching feature file as the recipe.

| Feature | File | Touches Superwhisper | Formal check |
|---|---|---|---|
| Wake word runs the command | [wake-command.md](wake-command.md) | no | none |
| Stop word | [stop-word.md](stop-word.md) | no | [verify-stop-word](../../verify-stop-word/SKILL.md) (a stop word ends the recording in time), [verify-stop-noise](../../verify-stop-noise/SKILL.md) (one noise after it does not undo the stop) |
| Stop word at the end of a long utterance | [stop-word-long-utterance.md](stop-word-long-utterance.md) | yes (stop-word endings paste; silence endings stay in history) | the same two |
| Wake word then dictation | [wake-dictation.md](wake-dictation.md) | yes | none |
| Automatic sessions without a wake word | [automatic-wake.md](automatic-wake.md) | yes | [verify-hud-blip](../../verify-hud-blip/SKILL.md) (a short non-voice sound never shows the HUD), [verify-hud-noise](../../verify-hud-noise/SKILL.md) (the HUD goes away in steady noise) |
| Speaker gate: automatic recordings of another voice are dropped, and 2 s+ stretches of another voice are cut from handed-off audio | [speaker-gate.md](speaker-gate.md) | SG9, SG4 yes (missing-mode config; SG4 automatic only) | none |
| Paste routing of automatic recordings (silence end never pastes, stop-word end pastes) | [paste-routing.md](paste-routing.md) | yes (real mode, TextEdit as target) | [verify-journal-append](../../verify-journal-append/SKILL.md) (the journal keeps each record's delivery value); the paste itself has no model |
| Local transcription without Superwhisper (LT0 engine baseline runs today; LT1–LT6 wait for the implementation) | [local-transcription.md](local-transcription.md) | LT0 reads its recordings only; LT5 yes | none |
| Only the user's voice starts a recording: speaker playback is echo-cancelled before the VAD (canceller tested on synthetic audio; the live path has not run on a Mac) | [playback-silence.md](playback-silence.md) | VO1 no (missing-mode config); VO2 yes | none |
| Action HUD latency: word end -> HUD waiting, split into HAL tail, hangover, and STT, with a hangover sweep | [action-hud-latency.md](action-hud-latency.md) | no (AL1 reads the real log; AL2 uses a missing-mode config and is cancelled before handoff) | none |
| HUD: vector glyphs, spinner until superwhisper finishes, check/cross, superwhisper's own toggle key and Esc | [hud-labels.md](hud-labels.md) | no (`$V hud`); the direct toggle recipe yes | [verify-hud-blip](../../verify-hud-blip/SKILL.md), [verify-hud-noise](../../verify-hud-noise/SKILL.md) (HUD.render phase table) |
| Pause while a Google Meet call holds the mic, resume when it ends (ordering is model-checked by the verify-meet-pause skill; MP0–MP8 need a live call) | [meet-pause.md](meet-pause.md) | no | [verify-meet-pause](../../verify-meet-pause/SKILL.md) |
| Microphone switching, built-in mic fallback on unplug, sharing the mic with superwhisper, and dictation on every input (drives the installed app) | [mic-switch.md](mic-switch.md) | MS1–MS3, MS7–MS12 no; MS4–MS6 yes | [verify-mic-fallback](../../verify-mic-fallback/SKILL.md) (which mic is used), [verify-mic-live](../../verify-mic-live/SKILL.md) (a mic that sends only zeros is left) |
| Config at launch and reload: the app starts with yesterday's settings, a broken edit keeps the previous ones, a rejected config gives the alert or `fatal:` | [config-launch.md](config-launch.md) | no | [verify-config-launch](../../verify-config-launch/SKILL.md) |
| Type into a chosen window by voice: an action with a `target` fills one registered field and sends only on 「送信」 | [voice-target.md](voice-target.md) | no | `TargetDelivery`, `TargetPreparation`, `TargetPlayback` in `tests/voice-control/` |
| Recovery when the app freezes: the watchdog relaunches it, or tells the user to restart `coreaudiod` (unit-tested; the live relaunch needs the installed app) | [hang-recovery.md](hang-recovery.md) | no | [verify-meet-pause](../../verify-meet-pause/SKILL.md) (the relaunch keeps the user's pause) |
| Text already put in a pane must not be listed as a triage request (adopted rule; expected to pass since #99; `tests/macos/PaneTriage/run.sh` checks it; the real-app drive is blocked) | [pane-triage.md](pane-triage.md) | yes (the real path needs a Superwhisper result) | the boundary state machine (`DeliveredNotListed`), [verify-triage-execution](../../verify-triage-execution/SKILL.md) |

## State machine

`../boundary/` holds a state machine of one Mac utterance crossing config, Superwhisper, the journal, the tmux pane, triage and send (`Boundary.tla`, `Boundary.cfg`, `view.mjs`). Run `boundary/check.sh` (`CHECK_FULL=1 sh tests/check.sh` does); read its results with the `/statechart` skill.

- Its rule `DeliveredNotListed` (text already put in a field or a pane is not listed as a request) is adopted. Before #99 it broke: `MacApp.swift` wrote journal delivery `null` before `routeDictation` when a pane might match and never updated it, and `WakeSafety.swift` sends `null` rows to triage. Since #99 `deliverWakeDictation` (`PaneRoute.swift`) writes `pane` or `paste` after the route.
- The runtime journey that replays it is [pane-triage.md](pane-triage.md). The rules `RunsOnGoodConfig` and `AtMostOnce` map to [config-launch.md](config-launch.md) and to the triage drive in `../SKILL.md`.

## Baseline preconditions

- `$V build` was run on the tree you are proving, and `$V doctor` exits 0.
- `V=.claude/skills/verify-voice-switch-mac/verify.sh`, run from the repo root.
- Use one `VS_RUN_ID` per proof so its runs share one evidence folder.
- Never drive the user's installed VoiceSwitch.app. Only drive `--simulate` processes this skill started. The one exception is [mic-switch.md](mic-switch.md), which needs the user's agreement first.

## Driving conventions

- Fixtures are Kyoko speech made with `$V say`. Put `[[slnc 800]]` or longer between phrases that must be separate utterances. Shorter gaps get merged into one utterance.
- The safe config (`config.safe.json`) has wake word `音声入力`, stop words `入力ストップ` and `st`, and no `dictation`.
- Feature configs go in your scratchpad. Keep `__EVIDENCE__` in commands so markers land in the evidence folder.

## Proof and skip reporting

- Quote the `heard:` line and the decision line that follows it.
- Name the marker file or Superwhisper result that proves the side effect.
- Report a feature that needs Superwhisper as not run when the user has not agreed to it. Do not report it as verified through the safe config.

## Feature entry contract

Each feature file starts with an H1 title and one paragraph describing the user-visible behavior. It then uses exactly four H2 sections in this order: `Sub-features`, `How to get to it (user POV)`, `Driving it with verify.sh`, and `Gotchas`.

