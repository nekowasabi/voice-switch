---
name: verify-voice-switch-wake
description: Drive VoiceSwitch wake-recognition surrogates with the .NET SDK on macOS or Linux (labeled recognized-text corpus, WakeReplay fixture logs, near-miss census, synthetic wake-acceptance manifests, and the automatic-session URL safety tests). Use when a change can alter whether a recognized phrase wakes or stays quiet. Real microphone audio, Mac, and Windows hardware stay unverified.
---

# verify-voice-switch-wake

The surface is a wake surrogate, not the tray app. A speaker's wake word is recognized on Windows by SAPI and on Mac by Speech. `verify.sh` uses neither those recognizers nor a microphone. It drives the same Core wake APIs and the existing replay tools on frozen recognized text.

`verify.sh` lives in this folder and finds the repo three directories above itself. From the repo root:

```sh
V="$PWD/.claude/skills/verify-voice-switch-wake/verify.sh"
```

Scratch root is `VS_WAKE_VERIFY_ROOT` (default `/tmp/voice-switch-wake-verify`). Evidence is `$VS_WAKE_VERIFY_ROOT/evidence`. Set `VS_RUN_ID` so each drive has its own folder. One `fixture-replay` at a time: its self-test rewrites `dotnet/VoiceSwitch.Windows.Core/DictationCore.cs` and restores it on exit.

`verify.sh` puts `~/.dotnet` on `PATH` itself. Where the SDK comes from mise, run `mise exec -- $V ...`.

This host is a stand-in. A run on a real microphone, a Mac, or a Windows desktop will not do these steps, and they stay unverified until one does:

- Build `wake-corpus` and `VoiceSwitch.WakeReplay` with the .NET SDK (8 or later) and call `DictationBoundaries` on JSON rows and on `tests/fixtures/wake_log_replay_sample.log`. No WAV is decoded and no recognizer runs.
- Score `scripts/wake_acceptance.py` on `fixtures/pass-manifest.json`. That file is verification scaffolding, not a product log.
- Run three existing `VoiceSwitch.Windows.Tests` checks with `--only`. The win-x64 tray executable is not started.
- Leave Swift unbuilt. Mac wake matching is not driven here.

A green surrogate is not a measured recognition rate.

## Launch

There is no resident process. Prepare the toolchain, build the two executables, then start one process per drive.

```sh
$V doctor
$V build
```

`$V build` exits 0 only when both executables were rebuilt without errors. The logs are `$VS_WAKE_VERIFY_ROOT/evidence/build-corpus.log` and `build-replay.log`.

Do not pass `-p:BaseIntermediateOutputPath`; it makes Core compile twice and fail with duplicate assembly attributes.

## Doctor

```sh
$V doctor
```

Doctor is read-only and names each missing prerequisite. The last line is `doctor: ok`. Anything else, do not drive.

## Drive

```sh
VS_RUN_ID=<name> $V drive <feature>
```

`<feature>` is one of `reading-match`, `fixture-replay`, `near-miss`, `acceptance`, `safety`. Recipes are in [features/README.md](features/README.md).

The command prints `exit: <code>` and `evidence: <folder>`. Its own exit code is the app exit code, then the line checks below. The lines each feature requires are in `drive()`; a missing one is printed and fails the drive.

## Evidence

Each drive writes `$VS_WAKE_VERIFY_ROOT/evidence/<VS_RUN_ID>/<feature>/`. When `VS_RUN_ID` is unset, the folder name is a timestamp. `$VS_WAKE_VERIFY_ROOT/last-evidence-path` points at the folder just written.

| File | Contents |
|---|---|
| `command.txt` | the argv, one token per line |
| `stdout.txt` | the process stdout |
| `stderr.txt` | the process stderr |
| `exitcode.txt` | the process exit code |
| `pid.txt` | the pid that was waited on |
| `git-head.txt` | `HEAD` when the drive started |

Proof standards:

- Drive the production wake APIs (`LeadingWake`, `EarlyWake`, `RejectedWake`) or the shipped replay and acceptance tools. A comment in a plan is not a result.
- Capture the command, both streams, and the exit code. For `reading-match`, the result is the `row` lines plus the `rule=` totals, not a single summary word.
- `false_wakes=0` is part of the result. A higher hit count with a new false wake is a failed drive.
- The corpus file's sha256 is part of the result. A quieter total that came from editing labels is a failed drive.
- `acceptance` does not measure recognition. It checks the evaluator against a synthetic manifest.
- `safety` must show the `PASS` line. `--only` with no matching name exits 0 and prints nothing, and that is a failed drive.
- These drives do not open a URL, paste, or touch the clipboard. Confirm that by the safety PASS lines, not by the name of the corpus tool.

## Cleanup

```sh
$V cleanup
```

If `$VS_WAKE_VERIFY_ROOT/active.pid` still names a live process whose command line contains `wake-corpus`, `VoiceSwitch.WakeReplay`, or `VoiceSwitch.Windows.Tests`, cleanup kills that pid. Any other pid is left alone. Cleanup then deletes `$VS_WAKE_VERIFY_ROOT/build`. Evidence under `$VS_WAKE_VERIFY_ROOT/evidence` stays, including the build logs. Cleanup does not delete the repo, the corpus, or `DictationCore.cs`.

## Helpers

`verify.sh` is the only helper. It is executable.

```sh
$V doctor
$V build
VS_RUN_ID=proof-reading-match $V drive reading-match
$V cleanup
```

After cleanup, `$VS_WAKE_VERIFY_ROOT/evidence/proof-reading-match/reading-match/stdout.txt` must still exist.

## Maintenance

When the wake APIs, the corpus rows, or the replay census change, run `/maintain-verification-skill` so this map stays honest.
