---
name: verify-voice-switch-grokbot
description: Prove what a Grok Bot wake-word action sends - the URL Windows and Mac would open, and the multipart fields a webhook action (tokenEnv, fields) would POST. Use when changing inputParam, grokbot prompt links, action URL query composition, webhook fields, or the grokbot example config/docs. Runs on macOS or Linux; the Mac half needs swiftc. Does not launch the Grok Bot app.
---

# verify-voice-switch-grokbot

A wake-word action hands the dictated text to a URL. Windows opens `rundll32 url.dll,FileProtocolHandler <url>` and Mac runs `/usr/bin/open -g -- <url>`. For Grok Bot the URL is `grokbot://app/v1/prompt?id=<BOT_ID>&text=<encoded message>`. An action with `tokenEnv` POSTs multipart fields to an `https://` URL instead.

The proof is the production code: `WakeAction.InputUrl` in `VoiceSwitch.Windows.Core` (what `SuperwhisperHandoff` opens) and `WakeAction.openArguments` / `postFields` in `Config.swift`, run on the same config and text. Nothing here opens a URL, so Grok Bot's composer, rundll32 and Launch Services stay unverified. Other surfaces: `verify-voice-switch` (Windows tray), `verify-voice-switch-mac` (macOS `--simulate`).

From the repo root:

```sh
eval "$(mise env -s bash)"   # dotnet; bash and zsh both read it
V=.claude/skills/verify-voice-switch-grokbot/verify.sh
$V build            # both probes, Core and the Tests project
$V doctor           # ok probe / ok build / ok mac probe; a build commit other than HEAD means rebuild
VS_RUN_ID=<name> $V drive <feature>
$V tests ["substring"]            # Windows.Tests, all or --only
$V swift-mirror baseline|grokbot  # source markers for the call sites and log lines a probe cannot run
$V win-build                      # optional: Release win-x64 compile
$V cleanup          # deletes the build only; no process outlives a drive
```

`<feature>` is a file stem from [features/README.md](features/README.md). `VS_GROKBOT_VERIFY_ROOT` moves the scratch root (default `/tmp/voice-switch-grokbot-verify`). Two drives can run in parallel under different `VS_RUN_ID`s. The user's `~/.config/voice-switch/config.json` is never read.

## Evidence

`$VS_GROKBOT_VERIFY_ROOT/evidence/<run>/<feature>/` holds `config.json`, `stdout.txt` / `stderr.txt` (`GOT` / `WANT` / `MATCH`), `mac.txt` (the Swift result), and, per recipe, `want.txt`, `exitcode.txt` and `swift-mirror.txt`. `cleanup` keeps it.

- Quote `GOT`, `WANT` and `MATCH mac`. `SKIP mac` means the Mac half was not proven; say so.
- Do not reimplement percent-encoding in a recipe.
- `--fire` runs `config.command` / `wakeURL`, not a named action. It is not proof here.
