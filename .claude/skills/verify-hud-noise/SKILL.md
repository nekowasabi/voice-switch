---
name: verify-hud-noise
description: Model-check (TLA+) that the macOS mic HUD goes away once nobody talks and the room settles into silence or steady noise (a fan or room tone on a raw mic, echoCancellation false). Use when a change touches the frame loop in Listener.consume (automatic session opening, the dictation branch's end conditions, the phase `defer`), MacDictationSession.noteSpeech / noteGap, Segmenter.push / isSpeech / rebaseFloor, rebaseFloorAfterNoWake, or the HUD phase table (hudView in Sources/voice-switch/HudView.swift) in Sources/voice-switch/MacApp.swift, HudView.swift and Segmenter.swift, and before claiming the "HUD never disappears" bug fixed.
---

# Verify the HUD hides in a quiet or steadily noisy room (TLA+)

Users reported the mic HUD staying on screen for good after dictating (2026-10-29). The runtime log showed the cause: after a Listener restart the Segmenter's noise floor starts below the room noise, every noise frame reads as speech, an automatic session opens on it, runs to maxSeconds, is dropped as "no speech", and the next one opens in the same second. `HudNoise.tla` models one pass of the frame loop per step, with the room choosing quiet, noise or voice each frame, and checks the property below. Real-app proof of a fix (the HUD log lines with a noise fixture) belongs in `../verify-voice-switch-mac` (`--simulate` with a noise-mixed fixture, look for `hud: hidden`); this skill covers only the loop logic.

## Property

| Name | Plain sentence | Harm if broken |
|---|---|---|
| `HudHidesWhenNobodyTalks` (liveness) | Once nobody talks and the room settles into silence or steady noise, the mic HUD eventually goes away and stays away. | The mic glyph never leaves the screen, a 60 s automatic session records the room over and over, and stop words and wake words stop working while it does. |

`TypeOK` is checked as an invariant.

## Status

**A 案の表示規則に同期し、今回の検査で性質に合格**。`HudVisible` は `dict = "auto"`（8316b74 以降、未確認の自動セッションは灰色の波形 `.listening`、確認後は青 `.autoRecording`。2026-12-08 に確認後だけの式から直した）。待機中のフレーズの灰色の波形はモデル外。

過去の実機確認（今回の再実行ではない）：`../verify-voice-switch-mac` の定常雑音音源では、再調整ありで `dictation vad: floor rebased floor=0.0010->0.0080 threshold=0.0240` の後に `hud: hidden` が続き、新しいセッションが開かなかった。再調整なしでは `ended by maxSeconds` の直後に再開するセッションが続いた。

## Run

```sh
sh .claude/skills/verify-hud-noise/check.sh
```

Pinned TLC v1.7.4 (`tla2tools.jar`, sha256 checked by the script, fetched with an authenticated `gh` into `~/.cache/tla2tools-v1.7.4/` on first run, shared with `verify-meet-pause`). Needs Java 11+. 合格出力は `Model checking completed. No error has been found.`。`sh check.sh <other.tla>` で写しを検査できる。

Read every result, pass or fail, with the `/statechart` skill: a violation as its shortest path in plain words, a pass as a chart of the states.

## Coverage record

Sync commit: `988b56a`。録音が終わるたびに `closeForDelivery` が `seg.reset()` を呼ぶ（e4f84ef、3247481）ことと、`liveRoomRMS` 未満のフレームでは雑音の基準を動かさない（2a20d83）ことまで反映済み。`08c3499` は Silero による発話の維持と、`maxSeconds` 終了の前後だけを読んで表に反映した。`988b56a` 以降のほかの差分は読んでいないので、同期コミットは進めていない。

| Model part | Code |
|---|---|
| `Frame` (one step) | one iteration of `for await frame in stream` in `Listener.consume` (MacApp.swift) |
| `speech` | `Segmenter.isSpeech`: `rms > threshold`, the HAL voice flag (`voiceBeingHeard()`), or Silero outside playback (`sileroSustained` in `Segmenter.push`, held one extra frame during a dictation); both detectors are modeled as voice only |
| `floorHigh`, `fh1` | `Segmenter.floor` / `threshold`; the floor follows non-speech frames only while `seg.adaptFloor = dictation == nil`, and not on a `"zero"` frame (`rms < Segmenter.liveRoomRMS`, a muted or starting device) |
| `uttLen`, `skipping`, `silent`, `close`, `head` | `Segmenter.push`: utterance buffering, `.head` past `maxFrames + hangover`, `.utterance` / `.tail` after `hangover` silent frames |
| dictation branch | `if var d = dictation { ... }`: `silentFrames`, end on `noWakeWord.endSilenceMs` or `maxSeconds`, `dictation = nil; session.clearRecentSpeech()` |
| `confirmed`, `c` | `Dictation.confirmed`, set by `wordCheck` (`agreedWordCount` >= `NoWakePolicy.minAgreedCharacters`); modeled as confirming on the first voice frame of the session |
| maxSeconds end → `floorHigh` | `if reason == "maxSeconds", d.origin.isAutomatic, !d.confirmed { rebaseFloorAfterNoWake(&seg) }` just before `closeForDelivery(d)`. `rebaseFloor` acts only while `skipping`, so it must run before that call resets the segmenter |
| `ended` → `uttLen`, `skipping`, `silent` cleared | `seg.reset()` in `closeForDelivery` |
| idle path opening | `MacDictationSession.noteSpeech()` while speaking, `readyForAutomaticStart` (Silero `heardVoice` when available, else `hasReachedMinimumSpeech`), `NoWakePolicy.onSpeech`, `automaticWakeAllowed()`, `dictation = Dictation(...)` then `continue` |
| idle path `head` → `floorHigh` | `rebaseFloorAfterNoWake(&seg)` on an over-cap head (the three call sites after the opening block) |
| `HudVisible` | `dict = "auto"`（未確認は灰色の波形 `.listening`、確認後は青 `.autoRecording`）。ウェイクの本文待ちとフレーズ待機の灰色の波形はこのモデルの対象外 |

Bounds (`HudNoise.cfg`): `MinSpeech = 1`, `Cap = 2`, `Hang = 1`, `EndSilence = 2`, `MaxAge = 4` frames. They keep the code's order (`minSpeechMs` 300 ms < `maxSeconds + hangover` 2.8 s < `maxSeconds` 60 s; `hangoverMs` < `endSilenceMs`), not its sizes.

Assumptions: `dictation.echoCancellation` is false (the user's config) and `noWakeWord` is on; `automaticWakeAllowed()` and `NoWakePolicy.onSpeech` always allow (voice activity gate off, as in the user's log); the HAL detector and Silero fire on voice only (Silero scoring steady noise as voice would keep a session open and is not modeled); the gap reset of `speechFrames` after `hangoverMs` is one frame; no hotkeys, wake words or stop words (nobody talks); `dictation.stopHold` is off (on, the silence end also waits for `StopHold.settled`: `HoldSilence.tla` in `verify-stop-word`).

## Does my change touch this?

Run `git diff 988b56a -- Sources/voice-switch/MacApp.swift Sources/voice-switch/HudView.swift Sources/voice-switch/MacDictationSession.swift Sources/voice-switch/Segmenter.swift` from the repo root and look for: the frame loop in `Listener.consume` (opening condition, the dictation branch's end conditions, where `.head` is handled, `seg.adaptFloor`, `speechFrames` resets), `Segmenter.push` / `isSpeech` / `rebaseFloor`, `rebaseFloorAfterNoWake`, the phase `defer`, or `hudView`'s `switch (phase, delivery)`. Any of these needs the matching model part updated before trusting the result.

## When it fails

1. Read the trace with `/statechart` and retell it as steps in code words.
2. Check each step against the code it names. If every step is something the code can do, it is a real bug: report it with that story and the harm. Do not weaken the property, narrow the room further, or remove a path.
3. If a step is something the code cannot do, the model is wrong: fix the model to match the code, and say what you changed.

## Updating the model after a fix

コードの変更を `Frame` / `HudVisible` に同期して検査する。写しで変更を外し、終了コードと違反文言の有無を記録する。失敗しない場合は何を検出できなくなったかを明記し、過去の反例を現在の証拠として使わない。表示式を旧式へ戻す検査は `../verify-hud-blip/break.sh` を使う。

`sh .claude/skills/verify-hud-noise/break.sh` は `maxSeconds` 終了時の再調整を外した写しで違反を要求する（`CHECK_FULL=1 sh tests/check.sh` が走らせる）。

`fh1` から `s # "zero"` を外しても、この性質は違反にならない。無音の機器で基準が下がっても、`maxSeconds` の再調整で HUD は最後に消えるため。消えるまでの長さ（実測 50〜105 秒）はモデル外。

The user prefers a code-level fix over threshold or floor tuning (2026-10-29), because a tuned floor breaks when the situation shifts.

## Not covered

- 無音を挟む物音（キーボード、ドア）：この性質は部屋の音が安定することを仮定する。未確認のセッションが開けば灰色の波形 `.listening` が出る（モデルの `HudVisible` に含む）。物音単独の点滅は `../verify-hud-blip` で検査する。
- 未確認の自動セッションが繰り返し開く退行は、灰色の波形 `.listening` が出続けるので 2026-12-08 から `HudHidesWhenNobodyTalks` が検出する（再調整を外す変異で違反）。
- `delivery` glyphs (`processing`, `done`, `saved`, `failed`) and their expiry timers; `.ended`'s 1.5 s; `notify` paused/resumed. These expire on their own and are left out.
- Superwhisper's own recording (`delivery = .recording`, `followDirectSuperwhisper`): a HUD left on after direct Superwhisper use is not modeled.
- The voice activity gate (`minVoiceSeconds`, `lastAutomaticBlock`), the speaker gate, `skipWhileMicInUseBy`, the follow-up window, early wake, wake-word dictations, stop words (see `ce14722`) and the window stop check.
- Timing: frames are only an order here; 2.5 s, 60 s and the floor's 5 % step are not modeled sizes.
