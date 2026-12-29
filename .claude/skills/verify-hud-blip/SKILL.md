---
name: verify-hud-blip
description: Model-check (TLA+) that a short sound that is not a voice (a cough, a keyboard, a door, speaker playback that blips the HAL voice detector) never shows the mic HUD on its own, on macOS and Windows, while someone who keeps talking still sees it. Use when a change touches the phase `defer` in Listener.consume, the HUD phase table (hudView in Sources/voice-switch/HudView.swift), voiceRecentlyActive / automaticWakeAllowed / minVoiceSeconds, the idle path's MacDictationSession.noteSpeech, Dictation.confirmed / wordCheck in Sources/voice-switch/MacApp.swift, or PublishPhase / Confirmed / CheckWords in dotnet/VoiceSwitch.Windows/DictationRuntime.cs, and before claiming the "mic HUD flickers on small sounds" bug fixed.
---

# Verify a non-voice sound never shows the mic HUD (TLA+)

Users saw the mic HUD flash again and again with nobody talking to the app (2026-10-31). The runtime log for 08:20-08:31 JST showed 61 `hud: waiting phase=hearing` against 4 `automatic confirmed by agreed words` and 2 wake-word starts; 98 phrases ended `automatic wake blocked: no voice activity` and 103 `shorter than minSpeechMs`. `HudBlip.tla` models one pass of the frame loop per step, with the room choosing quiet, noise or voice each frame and the HAL detector allowed to blip on noise for less than `minVoiceSeconds`, and checks both platforms' HUD rule against the properties below. Real-app proof of a fix belongs in `../verify-voice-switch-mac` (Mac `--simulate`) and `../verify-voice-switch` (Windows exe); this skill covers only the loop logic. `../verify-hud-noise` is the neighbour: it checks that the HUD goes away in a room that settles, and leaves bursts between silences to this skill.

## Properties

| Name | Plain sentence | Harm if broken |
|---|---|---|
| `NoiseNeverShowsHud` (invariant) | A sound that is not a voice never shows the mic HUD on its own; the HUD is up only when a voice was heard in the current phrase or session, and, after a stop word closed a recording, since that stop word. | The mic glyph flashes on coughs, typing and speaker playback, so the user can no longer tell when the app is really listening, and stops trusting it. |
| `VoiceShowsHud` (liveness) | Someone who keeps talking, and not only stop words, eventually sees the mic HUD. | A fix that simply hides the HUD passes the invariant; this one fails it, so the user still gets feedback that they are being recorded. |

`TypeOK` is checked as an invariant.

## Status

**A 案を採用済み。macOS・Windows とも両性質を満たす**。修正した点滅経路は次の 2 つ。

1. **待機中のフレーズ。** 自動入力を有効にしていると、再生中を除き連続する2フレームの音量と Silero の声判定がそろった時点で灰色の波形（`.listening`）を出せる。機器の声判定が必要な場合は同時に確認する。短い隙間で点滅させず、発話が終わったら戻す。自動録音を開始する条件は直近180ミリ秒に声の判定が3回。録音の点（赤・青）と灰色の予告は別に検査する。
2. **発声直後の自動セッション。** `voiceRecentlyActive()` により物音でセッションが開く経路は残るが、本文を聞いた自動セッションは `confirmed == false` の間、灰色の波形（`.listening`）だけを出す（2026-12-03 まで `.idle`）。確認後は青の `.autoRecording` / `.stopping` になる。ウェイクワードとアクションの本文待ちは `.waiting` を保つ。

Windows holds both properties because `PublishPhase` shows an active automatic session only once `Confirmed(session)` (agreed words, `CheckWords`), and an idle phrase is `DictationPhase.Idle`.

## Run

```sh
sh .claude/skills/verify-hud-blip/check.sh mac
sh .claude/skills/verify-hud-blip/check.sh windows
sh .claude/skills/verify-hud-blip/break.sh
```

Pinned TLC v1.7.4 (`tla2tools.jar`, sha256 checked by the script, fetched with an authenticated `gh` into `~/.cache/tla2tools-v1.7.4/` on first run, shared with `verify-hud-noise` and `verify-meet-pause`). Needs Java 11+ (`brew install openjdk` on the Mac). 合格時の出力は `Model checking completed. No error has been found.`。`sh check.sh <platform> <other.tla>` で写しを検査できる。`break.sh` は、旧規則に戻した写しと、停止後の声が無くても録音に戻る写しを検査し、どちらも非 0 終了と `Invariant NoiseNeverShowsHud is violated` の両方を確認したときだけ終了コード 0 を返す。

Read every result, pass or fail, with the `/statechart` skill: a violation as its shortest path in plain words, a pass as a chart of the states. `statechart.md` next to this file is a hand-drawn chart of the real code path from sound to judgement on both platforms; keep it in step with the model.

## Verification items for a noise fix (Mac and Windows)

A fix is done only when every row holds.

| # | Item | How | Pass |
|---|---|---|---|
| 1 | Noise alone never shows the HUD, Mac | `check.sh mac` with the model updated to the fix | `No error has been found` |
| 2 | Noise alone never shows the HUD, Windows | `check.sh windows` with the model updated to the change | `No error has been found` |
| 3 | A voice still shows the HUD, both | the same runs check `VoiceShowsHud` | no `Temporal properties were violated` |
| 4 | 旧規則への退行と、声なしの再開を検出する | `sh .claude/skills/verify-hud-blip/break.sh` | 終了コード 0（内部検査は非 0 かつ `Invariant NoiseNeverShowsHud is violated`） |
| 5 | Mac の実行ファイル、短い物音 | `../verify-voice-switch-mac` の `--simulate` で短い物音の音源を無音の間に置く | ウェイク開始・語の一致確認なしに、物音だけでマイク HUD が表示されない |
| 6 | Mac binary, a real phrase | the same skill with a spoken sentence fixture | `dictation session: automatic ... confirmed by agreed words` and a mic HUD line, delivery as before |
| 7 | Windows exe, short sounds | `../verify-voice-switch` with the same burst fixture | no `dictation phase: Recording` or `Waiting` in the log |
| 8 | 日常利用のログ | 1 日の利用後に `~/Library/Logs/voice-switch.log` を確認 | マイク HUD の表示が語の一致確認・ウェイク開始に対応する（`.hearing` は削除済みなので、そのログがないだけでは合格にしない） |

## Coverage record

Sync commit: `023209f`。A 案の表示変更、#150 の再生音声のエコー除去（再生中の門の切り替え）、取り消せる停止（`dictation.stopHold`）から録音に戻る経路を反映済み。`HUD.show` のアイコンはモデル外。

| Model part | Code |
|---|---|
| `Frame` (one step) | one iteration of `for await frame in stream` in `Listener.consume` (MacApp.swift); one analysed frame in `DictationRuntime` (DictationRuntime.cs) |
| `h`, `HalOK` | `voiceBeingHeard()` and the HAL listener in `watchVoiceActivity` (`kAudioDevicePropertyVoiceActivityDetectionState`) |
| `halRun`, `sinceVoice`, `gate` | `voiceActivity.onSince` / `lastVoiceEnd` (set only after a run of `minVoiceSeconds`), `voiceRecentlyActive()`, `automaticWakeBlock()` -> `Listener.noVoiceActivity` |
| `p`, `heard` | `playbackActive` / `playbackSuppressed` in `Listener.consume` (from `PlaybackEchoCanceller.process`, fed by `SystemAudioTap`). While playback is active the HAL flag is ignored and `automaticWakeBlock()` asks only `playbackSuppressed`; a suppressed frame reaches `noteGap`, not `noteSpeech`. Mac only |
| `tick` | nothing in the code: it changes every frame, because weak fairness ignores a frame that changes no variable, which hid a voice suppressed forever |
| `speech` | `Segmenter.isSpeech`: energy over threshold or the HAL flag; noise is assumed over the threshold |
| `speechFrames`, `phraseHAL` | `MacDictationSession.noteSpeech()` counts `speechFrames` and `phraseHAL`, reset after `hangoverMs` of gap (modeled as one frame) |
| idle path `dict' = "auto"` | `longEnough`, `NoWakePolicy.onSpeech`, `automaticWakeAllowed()`, `dictation = Dictation(... origin: origin)` |
| `w`, `dict' = "wake"` | a wake word or `macOS.actions` wake word recognized by `speaksWake` / `dictationStart` |
| dictation branch | `if var d = dictation { ... }`: `silentFrames`, end on `endSilenceMs` or `maxSeconds`, `dictation = nil; session.clearRecentSpeech()` |
| `held`, `k`, `b` | `held` in `Listener.consume`: `closeForDelivery(d)` then `held = d` (`stop`); `dictation = h` once `StopHold.finishListening(wentOn:)` returns true (`resume`), only over no recording or an automatic one (`replaceable`); `held = nil` once the ticket has a verdict (`decided`). `held[3]` is a voice behind the stop word: `wentOn` needs words there (see Assumptions). `a0` and `q0` leave the resumed recording's length and silence open. Mac only |
| `confirmed` | `Dictation.confirmed` via `wordCheck` / `agreedWordCount` (Mac); `confirmedSession` via `CheckWords` (Windows) |
| `HudMac` | `dict = "wake" \/ (dict = "auto" /\ confirmed)`。録音の点（ウェイクの `.recording` 赤、自動の `.autoRecording` 青）とウェイクの `.waiting`。未確認自動セッションと声と判定したフレーズの灰色の波形はモデル外 |
| `HudWindows` | `PublishPhase(DictationSession, long)` and `Confirmed(session)` |

`relaxedD2` の本文待ちは `dict = "wake"` に対応させる。`heardSpeech` と `stopHeard` の組合せはモデル外。実コードでは、macOS は自動入力の確認前に `.listening`、起動語や開始キーの受理後は `.waiting` を表示する。Windows は自動入力の確認前に `.idle` を保つ。各状態の表示は `tests/voice-control/Trigger.tla` と `tests/macos/HudView` でも確認する。

Bounds (`HudBlip-*.cfg`): `MinSpeech = 1`, `BlipMax = 2`, `MinVoice = 1`, `Recent = 3`, `EndSilence = 2`, `MaxAge = 4` frames. They keep the code's order (`minSpeechMs` 300 ms, `minVoiceSeconds` 0.09 s since f4bf3e9, both below the measured blips 725-1236 ms; before it the gate was 1.5 s, above them), not its sizes. Since #141 the blip rejection moved to Silero via `MacDictationSession.readyForAutomaticStart` / `heardVoice`, which the model does not have; `NoiseNeverShowsHud` still rests on `confirmed`.

Assumptions: `dictation.echoCancellation` is not `false` (the user's config), so the voice activity gate is on and the detector exists; `noWakeWord` is on; `lastAutomaticBlock` is nil or `noVoiceActivity` (no app holds the mic); the detector is on for every voice frame and never on in silence; a blip on noise lasts less than `minVoiceSeconds`; the agreement recognizers work and agree on no words for noise, and a voice says more than fillers (since #143 a filler-only transcript counts as no words and never confirms) (on Windows a recognizer that throws confirms the session, which would show the HUD on noise; on the Mac the session stays unconfirmed); `wentOn` hears no words in noise behind a stop word, so only a voice resumes a recording (`Segmenter.ownVoice` alone does not ensure it: Silero, or during playback any sound independent of it, sets it; `StopHold.wentOn` asks for the words twice because Apple Speech alone hears some in room noise); on Windows `agreedCharacters != null`; a wake word needs a voice; a voice over playback counts as double talk (`PlaybackEchoCanceller.processBlock`: `nearEnd`, or mixed evidence with `strongNearEnd` or `mixedVoice`; a voice that meets none of them is suppressed and shows no HUD, which breaks `VoiceShowsHud` without this assumption. The real canceller did this on synthetic audio: headphones, so no echo to lock the delay on, see `VO12` in `../verify-voice-switch-mac/features/playback-silence.md`); no speaker gate is configured or the voice is the enrolled speaker (since #141 a rejected speaker ends the automatic session with a cooldown, a path the model does not have).

Windows で一致認識器がない場合は `Confirmed(session)` が自動セッション開始時から真となり、物音でも表示され得る。この構成はモデルの仮定外。

## Does my change touch this?

Run `git diff 023209f -- Sources/voice-switch/MacApp.swift Sources/voice-switch/PlaybackEchoCanceller.swift Sources/voice-switch/HudView.swift Sources/voice-switch/MacDictationSession.swift dotnet/VoiceSwitch.Windows/DictationRuntime.cs` from the repo root and look for: the phase `defer` and `hudView`'s phase table, `playbackActive` / `playbackSuppressed`, `voiceRecentlyActive` / `automaticWakeBlock` / `minVoiceSeconds` / `watchVoiceActivity`, the idle path's `speechFrames` / `phraseHAL` / automatic opening, `Dictation.confirmed` / `wordCheck`, `held` / `StopHold`, or Windows `PublishPhase` / `Confirmed` / `CheckWords`. Any of these needs the matching model part updated before trusting the result.

## When it fails

1. Read the trace with `/statechart` and retell it as steps in code words, as in "Status" above.
2. Check each step against the code it names. If every step is something the code can do, it is a real bug: report it with that story and the harm. Do not weaken the property, shorten `BlipMax`, or remove a path.
3. If a step is something the code cannot do, the model is wrong: fix the model to match the code, and say what you changed.

## Updating the model after a fix

Mirror the code change in `HudMac` / `HudWindows` or `Frame`, run both platforms, and expect a pass. Then put the old rule back in a scratch copy and confirm it fails again (item 4). Move the sync commit only then.

Variants:

- **Break, Windows shows an unconfirmed session** (`HudWindows == dict # "none"`, i.e. `Confirmed` always true): fails `NoiseNeverShowsHud` in 2 states.
- **Break, Windows never shows an automatic session** (`HudWindows == dict = "wake"`): passes the invariant and fails `VoiceShowsHud`, which is why the liveness property is there.

## Not covered

- Superwhisper's own recording (`delivery = .recording`), delivery glyphs (`processing`, `done`, `saved`, `failed`) and their timers, `.ended`, `.followup`, `notify`.
- The Windows opening gate (`SpeechGate.VoicedWindows`, speaker gate): modeled as always allowing, which only adds behaviors.
- Mac の `checks.sourceReady` / `seg.sourceReady`：再生中に始まった自動録音は、再生音と別の声を確認するまで HUD を出さない（e3244f7）。その声が確認できない話し手には `VoiceShowsHud` が成り立たない。
- Held phrases (`MacDictationSession.finishIdlePhrase()` / `takeHeldPhrase()`), early wake, stop words, the window stop check, hotkeys.
- 停止後の声が語として聞き取られたか（`wentOn`）。モデルは声があれば戻れるとする。語が要ることは `../verify-stop-word` の `StopHold.tla` の `OnlyWordsUndo` が検査する。
- The floor and `rebaseFloor` (see `../verify-hud-noise`); noise here is always over the threshold.
- Timing: frames are only an order; 300 ms, 1.5 s and the recognizer delay before `confirmed` are not modeled sizes.
