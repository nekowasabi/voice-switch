# Only the user's voice starts a recording

An automatic recording should start only when the user speaks into the microphone. Sound from the speakers (a video, music, a call) must not start one, because a recording that sits in 録音中 blocks the user's own dictation. The microphone stays raw, so other apps still record it. When `dictation.echoCancellation` is absent or true, two things hold back the speakers. First, `SystemAudioTap` (since #150) captures what every app plays through a CoreAudio process tap, and `PlaybackEchoCanceller` subtracts it from each microphone frame. While something plays, recognition hears the subtracted audio, and a frame that holds only echo opens nothing (`automatic wake blocked: playback echo suppressed`). Second, while nothing plays, or when the tap is unavailable, the input's HAL voice activity detector must hear a voice (`automatic wake blocked: no voice activity`, `mic-switch.md` MS11). The IDs and pass conditions match the Windows file `verify-voice-switch/features/playback-silence.md` (`VO1` to `VO10`). Keep the two in step.

## Sub-features

`VO1` to `VO11` have not run on a Mac. The canceller alone runs in `tests/macos/PlaybackEchoCanceller/run.sh` (`tests/check.sh` does), on synthetic audio.

- `VO1` playback alone starts nothing: a speech clip played on the Mac's speakers for 30 s while nobody talks gives no `automatic` session line in the live log.
- `VO2` the user over playback starts a recording, and Superwhisper's text has the user's words and none of the video's.
- `VO5` the user alone is unchanged: the same dictation with and without `"echoCancellation": false` gives the same text.
- `VO6` to `VO10` as on Windows.
- `VO11` the video keeps its volume while voice-switch listens (the tap does not mute).
- `VO12` headphones: with music on headphones the mic holds no echo, and the user's normal voice still starts a recording.

## How to get to it (user POV)

- Turn on automatic sessions. Play a video on the speakers. Without this feature a recording starts by itself; with it voice-switch stays idle until you speak.

## Driving it with verify.sh

`$V build` のあと、`mise exec -- python3 tests/voice-control/replay.py --binary ~/Library/Caches/voice-switch-verify/build/release/voice-switch --case video --case overlap --case auto-gap --case auto-room` で合成参照音を試せる（`--binary` が無いと `.build/release` を使う）。`--simulate` では実機の音声タップは起動しない。以下の出力機器の試験は別途実機で行う。

- `VO1`: start listening, `afplay <speech.wav>` for 30 s, nobody speaks. Pass: the log has `playback tap: on rate=` and no automatic session. Control: the same with `"echoCancellation": false` must start one.
- `VO11`: with music playing, start and stop listening; the music level must not change.
- `VO12`: play music on headphones, say a sentence at a normal level. Pass: `dictation session: automatic`.

## Gotchas

- `playback tap: unavailable (...)` names the CoreAudio step that failed. The app then relies on the HAL detector alone.
- `playback tap: default output changed, restarting` follows a change of output device.
- 再生中はマイク信号と参照音の遅れと相関を調べ、独立した声を遅れの確定前から通す。抑制した区間の認識用・録音用の音は無音とし、時間幅を保つ。自動起動と起動語・停止語の判定では180ミリ秒の範囲に声の検出が3回必要。出力機器の切り替え、参照の途切れ、小声、ヘッドホンも別々に試す。
- `"echoCancellation": false` turns off both the tap and the gate.
