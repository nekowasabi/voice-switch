# Recovery when the app freezes

CoreAudio calls can wait forever when `coreaudiod` is stuck, and then the menu and the HUD stop responding. A watchdog (`Listener.watchStart`, `hangAction` in `ListeningPolicy.swift`) watches the main thread and relaunches the app after 20 s without an answer. After two relaunches in a row that freeze again, it shows one dialog that tells the user to run `sudo killall coreaudiod`, and relaunches once the app answers again.

## Sub-features

- `HR1 relaunch.` A frozen app logs `main thread hung for <n> s, relaunching` and starts again by itself. If the user had paused, it starts paused.
- `HR2 ask.` The third freeze in a row logs `asking the user to restart coreaudiod` and shows the dialog once. 60 s of normal answers resets the count.
- `HR3 paused too.` The timers that keep running while paused do not freeze the menu, because they read the microphone's use off the main thread.

## How to get to it (user POV)

- It starts by itself when the menu bar icon stops responding. Wait about 25 s.

## Driving it with verify.sh

- **Decisions (HR1, HR2).** `python3 -m unittest tests.test_hang_watchdog` (`tests/check.sh` runs it) compiles the real `hangAction` and checks each limit, and that the watchdog starts before the first CoreAudio call.
- **The pause over a relaunch (HR1).** `sh tests/macos/ListeningPolicy/run.sh` checks what the relaunch hands over, and `sh .claude/skills/verify-meet-pause/check.sh` checks that no order of steps loses the pause.
- **Live relaunch.** Not driven: the watchdog runs only from a `.app` bundle, and the relaunched app opens the microphone beside the user's own VoiceSwitch.app. With the user's agreement, quit their app, run `VOICE_SWITCH_TEST_START_HANG=60 ~/Applications/VoiceSwitch.app/Contents/MacOS/voice-switch`, and expect the HR1 line and one new process within about 25 s. The relaunch drops that variable, so it happens once.

## Gotchas

- `--simulate` is not a `.app` bundle, so the watchdog never runs there.
- HR2 needs a `coreaudiod` that stays stuck. The test variable cannot produce it.
