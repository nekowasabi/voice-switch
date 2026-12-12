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

`--simulate` feeds a file and never calls `Listener.start`, so the tap never starts and it cannot prove this feature. Use the installed app only with the user's agreement. The first start asks for permission to record system audio.

- `VO1`: start listening, `afplay <speech.wav>` for 30 s, nobody speaks. Pass: the log has `playback tap: on rate=` and no automatic session. Control: the same with `"echoCancellation": false` must start one.
- `VO11`: with music playing, start and stop listening; the music level must not change.
- `VO12`: play music on headphones, say a sentence at a normal level. Pass: `dictation session: automatic`.

## Gotchas

- `playback tap: unavailable (...)` names the CoreAudio step that failed. The app then relies on the HAL detector alone.
- `playback tap: default output changed, restarting` follows a change of output device.
- While something plays, the HAL detector is ignored. A voice passes only when the canceller calls it double talk, and the bar depends on whether the canceller has locked the playback's delay. Before the lock only a mic 1.5 times the playback's power passes, and recognition hears the rest at a tenth of its level. After it, a voice under 0.008 RMS is still treated as echo. Headphones leave no echo to lock on: on synthetic audio (music 0.115 RMS, voice 0.044 RMS, no echo) the first 4 s of speech were treated as echo. Not confirmed with a live mic; `VO12` decides it.
- `"echoCancellation": false` turns off both the tap and the gate.
