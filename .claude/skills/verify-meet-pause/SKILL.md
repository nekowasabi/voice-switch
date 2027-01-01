---
name: verify-meet-pause
description: Model-check (TLA+) that the macOS listener stays off during a Google Meet call in Chrome or Edge, never reopens the mic through a restart path, keeps a manual pause or resume, stays off while the configured pause mic is plugged in, and resumes after the call. Use when a change touches ListeningPolicy, AppDelegate.followMeet / applyMeet / reconcileListening / togglePause / selectDevice / followPauseMicrophone / launch, or Listener.start / stop / startRetrying / restart / attemptStart / checkStall in Sources/voice-switch/MacApp.swift.
---

# Verify the Meet pause (TLA+)

voice-switch on macOS pauses while Chrome or Edge holds microphone input (a Google Meet call) and resumes when the browser lets go. `MeetPause.tla` explores every order of call start/end, the 2 s poll, launch, the menu toggle and pause hotkey, mic selection, plugging the pause mic in and out, and every listener restart path, and checks the properties below. Real-app acceptance items (which bundle ID Chrome reports, 🔕/🔔 timing) live in `../verify-voice-switch-mac/features/meet-pause.md`; this skill covers only the ordering logic.

## Properties

| Name | Plain sentence | Harm if broken |
|---|---|---|
| `MicOffInCall` (MP-F1) | Once the app has acted on the call, the mic is closed unless the user resumed during that call. | voice-switch hears the meeting and pastes or runs commands from it. |
| `HeldMeansOff` (MP-F1) | While the Meet hold is on, nothing has reopened the mic. | Same, through a restart path. |
| `ManualPauseKept` (MP-F2) | After the user pauses, nothing reopens the mic: not the call ending, and not the relaunch of a frozen app. | A user who turned voice-switch off finds it listening. |
| `ResumeKept` | After the user resumes during a call, the app does not pause again until that call ends. | The app undoes the user's choice a moment later. |
| `PauseMicOff` | The mic is closed while the `pauseMicrophoneName` mic is plugged in. | voice-switch hears what the user is recording with that mic. |
| `HeldResumes` (MP-F3, liveness) | A hold whose call has ended eventually listens again, unless another call started, the user paused, the pause mic is plugged in, or an alert reported a failed start. | voice-switch stays silently off after every call. |

## Run

```sh
sh .claude/skills/verify-meet-pause/check.sh
```

Pinned TLC v1.7.4 (`tla2tools.jar`, sha256 checked by the script, fetched with an authenticated `gh` into `~/.cache/tla2tools-v1.7.4/` on first run). Needs Java 11+. About 5 s. A pass ends with `Model checking completed. No error has been found.` `sh check.sh <other.tla>` checks a copy, which is how broken variants are tried.

Read every result, pass or fail, with the `/statechart` skill: a violation as its shortest path in plain words, a pass as a chart of the states. Pass `view.mjs` with `--view`. The whole model is past the 500-state limit of the chart, so draw a scratch copy with `mic = FALSE` in `Init` and without `PauseMic` in `Next`.

## Coverage record

Sync commit: `f608a01` (the model was last confirmed to describe the code at this commit).

| Model action | Code (Sources/voice-switch/MacApp.swift) |
|---|---|
| `meet`, `userWants`, `mic`, `Should`, `OffersPause`, `Configure` | `ListeningPolicy` (ListeningPolicy.swift) |
| `Reconcile` | `AppDelegate.reconcileListening` |
| `Read` | `AppDelegate.activeMeetBrowser`, which moves `meetReads` on |
| `PollRead` | `AppDelegate.followMeet` (2 s timer) and the read in `pollMicInUse`, on the `mic-poll` queue |
| `PollApply` | the `then` closure of `pollMicInUse`, on the main thread: dropped when `meetReads` moved, else `applyMeet` |
| `Launch` | `applicationDidFinishLaunching` from `captureReady = true` to `reconcileListening`, one main-actor step |
| `Relaunch` | `Listener.watchStart` (`hangAction` is `.relaunch`): `open -n` with `relaunchEnvironment`, then `_exit`. `Listener.userPaused` is the model's `userOn`. The model's `Toggle` is one step, so `togglePause` records the choice before its first CoreAudio call, which can hang (anchor `TogglePauseFirst`) |
| `Toggle` | `AppDelegate.togglePause` (menu item and `MacWakeShortcuts` pause hotkey) |
| `SelectDevice` | `AppDelegate.selectDevice` |
| `PauseMic` | `AppDelegate.followPauseMicrophone`, from the device-list listener |
| `Restart` | `AVAudioEngineConfigurationChange` (acted on by `checkSilence`), `reroute` and `applySilent` (`wanted`), and `checkStall` (`running`) |
| `RetryOK` / `RetryNoop` | the 10 s closure in `Listener.attemptStart` |
| `AttemptStart` | `Listener.attemptStart` / `start()` (start sets `wanted = true` on success) |
| `inCall` | `micInUse(by: AppDelegate.meetBrowsers)` |

The model assumes config `pauseDuringMeet` is true. When it is false (`meetEnabled`), the timer is not started and `activeMeetBrowser` returns nil, so only the other actions remain.

Each action except `PollRead` is one main-thread step in the code. The call state is read off the main thread since `aae5d4a`, so the user can act between the read and its use. If a change moves any of these onto another thread or splits one across an `await`, the model no longer describes it.

## Does my change touch this?

Run `git diff f608a01 -- Sources/voice-switch/MacApp.swift Sources/voice-switch/ListeningPolicy.swift Sources/voice-switch/Config.swift` from the repo root and look for any function in the coverage table, anything that writes `Listener.wanted`, or a new caller of `listener.start()` / `attemptStart()`. A new caller of `start()` is a new action: add it to the model before trusting a pass.

## When it fails

1. Read the trace with `/statechart` and retell it as steps in code words (e.g. "call starts → poll stops the listener → user picks a mic → selectDevice starts it → mic open during the call").
2. Check each step against the code it names. If every step is something the code can do, it is a real bug: report it with that story. Do not weaken the property or remove the action.
3. If a step is something the code cannot do, the model is wrong: fix the model to match the code, and say what you changed.

## Updating the model after an intended change

Mirror the code change in the matching action, run the check, then try one broken variant of your new code (below) and confirm it fails. Move the sync commit only after the model describes the code at the new commit.

Broken variants already seen failing (try one after editing the model):

- Drop the `reads == meetReads` check (in `Read`, `poll' = poll`): `ResumeKept` fails. The poll reads "no call", a call starts, the user resumes, and the old answer clears the override.
- Pause with `halt()` instead of `stop()` (in `Reconcile`, the `stop()` branch keeps `wanted`): `ManualPauseKept` fails.
- The poll resumes whatever the user chose (in `PollApply`, `Reconcile(wanted, TRUE, FALSE)`): `ManualPauseKept` fails.
- Resume with `start()` instead of `startRetrying()` (one failed attempt drops `wanted`): `HeldResumes` fails.
- `Relaunch` starts with `userWants' = TRUE`, as every relaunch did until 2027-01-01: `ManualPauseKept` fails.
- `shouldListen` ignores `microphoneConnected`: `PauseMicOff` fails.
- A dropped answer leaves `meetPolling` set (`poll` stays `"stale"`): `HeldResumes` fails.

## Not covered

- Whether the bundle IDs in `meetBrowsers` are the ones Chrome/Edge report (feature file MP0).
- `micInUse` returning nil on a CoreAudio error (read as "call ended"), and a browser briefly releasing the mic mid-call; the model treats both as a call ending.
- Any Chrome/Edge mic use counts as a call; Meet itself is not identified.
- The call check at launch only removes a window of up to one poll (2 s); removing it does not fail the model, because `MicOffInCall` starts after the app has acted on the call.
- The pause mic noticed by `togglePause` or `selectDevice` before its device notice: the model plugs it only through `PauseMic`.
- A `coreaudiod` that never answers the poll: the poll stays open and the app keeps its last decision.
- A relaunch during a call forgets that the user resumed in that call, so the app pauses again until the call ends or the user resumes.
- A freeze that starts before `captureReady`, and an `open -n` that fails, which leaves no app running.
- A Superwhisper recording already open when the call starts; HUD text; `refresh()` titles.
- Timing: 2 s and 10 s are only orderings here.
