# voice-switch

Voice Switch starts dictation by voice and can enter text in a configured application, window and input field. Add a send instruction to submit the text. See the [macOS example](config.example.macos-target.json), [Windows example](config.example.windows-target.json), [Japanese voice command guide](docs/voice-control.md) and [statecharts](docs/requirements/voice-control-statecharts.md).

[日本語](README_ja.md)

The bundle identifier is `local.voice-switch`. `Info.plist` sets `LSMinimumSystemVersion` to 26.0.

## Platforms

| | macOS | Windows |
|---|---|---|
| Menu / tray UI | Menu-bar app | Console resident and WinForms tray host |
| Dictation HUD, finish and cancel keys | HUD and event tap | Top-center HUD and `WH_KEYBOARD_LL` hook, hand test pending |
| Wake-word recognition | Apple SpeechTranscriber over segmented utterances | Windows SAPI constrained grammar for configured words |
| Superwhisper hook | `open -g superwhisper://record` | `rundll32 url.dll,FileProtocolHandler superwhisper://record` |
| Build | `make` | `PC=wsl make` |

See [BUILD.md](./BUILD.md) for `$PC` details and verification.

## Install (macOS)

`make install` builds a release binary, wraps it as `VoiceSwitch.app`, ad-hoc signs it as `local.voice-switch`, copies the app to `~/Applications`, copies `config.example.json` to `~/.config/voice-switch/config.json` when that file is missing, and opens the app. The first install also downloads the Whisper model (about 550 MB) to `~/Library/Application Support/voice-switch/models/`; `make model` fetches it alone.

`make uninstall` quits the app and removes that copy. `make logs` follows `~/Library/Logs/voice-switch.log`.

## Permissions

The app asks for the microphone and for on-device speech recognition. While a dictation is recording it also installs a keyboard tap for superwhisper's record and cancel shortcuts, which needs Accessibility. Until that is granted, the log says `hotkey: Accessibility not granted yet`.

## Config

`$VOICE_SWITCH_CONFIG`, or `~/.config/voice-switch/config.json` when that variable is unset. The file is re-read between utterances when its modification time changes.

`command` and `stopCommand` are run with `/bin/sh -c`. The sample file is `config.example.json`.

For direct macOS URL actions, set `macOS.wakeURL` / `macOS.stopURL` (for example `superwhisper://record/start` and `superwhisper://record/stop`). Each overrides its corresponding command; keep `command` for compatibility. Wake actions require command mode (`dictation` absent); `--fire` tests the wake action directly. See the [complete URL example](config.example.macos-url.json) and [settings, errors, and Mac verification steps](docs/macos-url-actions.md). Windows .NET continues to use its existing commands.

A wake word has to be the whole utterance. The sample words are `音声入力`, `音声入る`, `おんせい`, `音声に入るよ`, `音声に入る`, and `音声によって`, with locale `ja_JP`.

If `dictation` is absent, a lone wake word runs `command`. In the sample, that command is `open -g superwhisper://record`.

If `dictation` is present:

- A lone wake word starts a dictation and waits for speech. The sample wait is `startTimeoutMs` 3000. Silence before any speech cancels it.
- An utterance that starts with a wake word and continues is recorded until about `endSilenceMs` of silence (sample 1200), a stop word, superwhisper's record shortcut, or `dictation.maxSeconds` (sample 60). The wake-word audio is cut.
- The wav is opened in superwhisper. The app polls `dictation.recordingsDir` (sample `~/Documents/superwhisper/recordings`) for a new `meta.json`, reads `llmResult` or else `result`, and logs the length. That string then goes through the pane routing below. The code activates the app that was frontmost when the wake word was heard, while superwhisper is frontmost, so superwhisper does not skip its paste.

`dictation.journalDir` stores each utterance that enters history as text on this device. The default directory is `~/Library/Application Support/voice-switch/journal` on macOS and `%LOCALAPPDATA%\voice-switch\journal` on Windows. A directory holds one `yyyy-MM-dd.jsonl` file per day. A path ending in `.jsonl` is a single file. `~` and `%LOCALAPPDATA%` expand the same way as `recordingsDir`. An invalid or unwritable path is logged with `dictation journal:` and `using default`, and the default directory is used. The directory mode is `0700` and the file mode is `0600`. Deletion is by day and by entry. There is no viewer. Audio is not kept. `dictation.journalTaskFile` optionally points at a small task file an external updater refreshes; the task read at append time is recorded as `taskchute`, and lines carry `taskchute` null when the key is unset or the file cannot be used.

`dictation.missCaptureDir` (macOS only; unset keeps nothing) keeps the audio of each closed utterance of at most 3 s that did not wake, as a WAV in that folder, plus one `misses.jsonl` line (`at`, `wav`, `text`, `ms`). Only the newest 300 WAVs are kept. It exists to replay missed wake words through the recognizer later.

Each JSONL row has `id`, `timestamp`, `text`, `origin`, `endReason`, `recordingSeconds`, `schemaVersion` (1), `focusApp`, `taskchute`, and `delivery`. The intended destination at append time is `paste` for app paste, `sticky` for a pinned app field, `pane` for a pinned tmux pane, `action` for a wake action, or `history` when the text stays in history. The value is `null` if the destination is still undecided, for example when pane routing runs after append. Older rows may omit `delivery`.

Run `python3 scripts/journal_triage.py list YYYY-MM-DD` to group entries with `history` or no delivery into requests, thoughts, and unjudged entries. The list counts filler and omits its text. The CLI defaults to JSON and accepts `--format text`. Use `--root` to select a journal directory or a single JSONL file. By default the CLI reads the parent of the configured `dictation.journalDir` or the default journal directory. For a directory it reads daily files there and in device subfolders one level below, excluding dot directories. The journal stays read-only.

With `TYPESAFE_API_KEY` or `JEV_API_KEY`, the CLI sends one request per uncached entry, including automatic recordings. The state contains the utterance text and start mode, the app and task names, local time, and up to two earlier entries eligible for listing from the same device within 60 seconds. `--no-context` sends only the utterance text and start mode. The CLI reuses answers from `~/Library/Caches/voice-switch/triage/<device>/<day>.jsonl` while the question wording stays the same. A failed request or invalid answer yields `unjudged:error`. Without a key or with `--no-jev`, a single match to a marker such as `task:`, `research:`, `draft:`, or `agent:` gives the corresponding request. Zero or multiple marker matches give `unjudged:no-jev`.

`review [YYYY-MM-DD]` ranks entries for correction. `label <id> <destination>` records the correct destination in `.triage/labels/<device>-cli.jsonl` under the journal root. Use `thought`, `filler`, an `unjudged:<stage>` value, or one or more of `action:self_task`, `action:look_up`, `action:write_text`, and `action:computer_change`. `eval` scores the saved answers and writes a report under `.triage/reports/`. `tune` proposes thresholds using the saved answers and writes `.triage/thresholds.json` when an accepted proposal is applied with `--apply`. The default probability bands are 0.3 or below for no and 0.7 or above for yes.

### Sending spoken requests on macOS

Set `dictation.triage.enabled` to `true` and restart VoiceSwitch to classify new journal entries whose delivery is `history` or unset. The Requests window opens from the menu bar and shows items that need review, items about to send, and today's sent history. The badge counts items needing review. Cancel a pending item during the countdown, send it early, or pause automatic sending in the window. A request interrupted during sending requires a manual decision after restart. Correcting a sent item's kind records a label without sending it again.

```json
{
  "enabled": true,
  "graceSeconds": 300,
  "routes": {
    "self_task": {"command": "/absolute/path/voice-switch/scripts/memo-inbox-add task", "heavy": false, "graceSeconds": 60},
    "write_text": {"command": "/absolute/path/voice-switch/scripts/memo-inbox-add draft", "heavy": false},
    "look_up": {"url": "grokbot://prompt?text={text}"}
  }
}
```

Place this object at `dictation.triage`. Route keys are `self_task`, `look_up`, `write_text`, `delegate`, and `computer_change`. Each route uses the same URL, HTTPS POST, or command settings as `macOS.actions`. A command receives the text on stdin. The memo helper uses Python 3 and appends one JSON line to `VOICE_SWITCH_MEMO_INBOX` or `~/repos/changelog/voice-switch-inbox.jsonl`. It never edits changelogmemo: the changelog skill, the only writer of changelogmemo, pulls new inbox lines in the next time it runs, so the two never write the same file. The default grace period is 300 seconds and `heavy` defaults to `true` per route. Uncertain or multiple classifications, missing routes, and heavy routes whose extra check scores below 0.7 require review. So do the first five sends to a destination and requests to the same destination within 60 seconds.

For requests without a named recipient, Muse takes priority when configured for `delegate` or `look_up`. Give the route a name such as `Muse（依頼）` or set `callNames` to `["Muse", "ミューズ"]`. An explicit recipient takes precedence. Ambiguous requests can suggest Muse for review. Only clear notes are forwarded to the memo handler.

Jev receives the current utterance text and start mode, app and task names, local time, and the text and age of up to two prior eligible entries from this device in the last 60 seconds. The extra heavy-route check also includes the kind and destination name. Triage is off by default. Without a Jev key, items require manual review. The app reads `.triage/thresholds.json` under the journal root and saves corrections to `.triage/labels/<device>-app.jsonl`. Request history and pending deadlines are stored in `~/Library/Application Support/voice-switch/proposals.jsonl`.

See the [execution design](docs/journal-triage-execution.md).

`stopWords` said on their own end an in-progress dictation. If an app in `skipWhileMicInUseBy` is using the microphone instead, the same word runs `stopCommand`. The sample word is `入力ストップ`. When `stopWords` is absent, the locale picks a default: `入力ストップ` for `ja-JP` (also when `locale` is unset) and `stop dictation` for `en-US`; other locales get none. A value you set, including `[]`, is never replaced. Pick a word in your locale that rarely appears in body text, so ordinary dictation does not end the input. (macOS default: not verified on a Mac.) The sample `stopCommand` is the same superwhisper record URL, which toggles.

On macOS, `"stopHold": true` in `dictation` lets words take a stop back. The recording ends as soon as the stop word is heard, and if you go on talking before the text is pasted, it continues and nothing is pasted. It works where voice-switch pastes the text itself: `pasteMode` names a mode with auto-paste off, and the recording is neither an action nor sticky. Off by default.

`dictation.echoCancellation` defaults to true. On macOS, Voice Switch pairs playback with microphone samples at capture time. Detected echo becomes silence in both the recording and the wake and stop detectors. During playback, a trigger must have a cluster of voice detections within the same utterance. Windows uses a communications stream. A missing reference, an external speaker or strong reflections can still cause false triggers or mask quiet speech. Setting this option to false disables the playback filtering.

On Windows, a stop word spoken after body text is often absorbed by the dictation grammar. `dictation.dedicatedStopRecognizer` (Windows only; sample `false`) sends the same PCM to a second SAPI engine that loads only a wildcard plus the stop words. When the normal path finds no standalone stop, the body ends at that stop word. Human voice and keyboard noise are unmeasured, so the sample stays off. macOS decodes the key and does not use it. See [docs/stop-word-recognizer.md](docs/stop-word-recognizer.md).

A wake word is ignored while an app in `skipWhileMicInUseBy` has the microphone open. Dictation is skipped when the frontmost bundle id is in `dictation.excludeBundleIDs`.

Set `dictation.superwhisperMode` to a Superwhisper mode key or display name with `autoPaste` set to false. URL and command actions use their own mode, the configured default, or the active mode in that order. If Voice Switch cannot verify that auto-paste is off, it withholds the action and tries to save a local transcript for recovery. Ordinary wake dictation leaves pasting to Superwhisper.

To keep a change such as “15 copies” becoming “5 copies” out of VoiceSwitch history and deliveries, add `"preserveTranscriptModeNames": ["Dictation", "Automatic cleanup"]` to `dictation` on Mac or Windows. List the unique display names of the Superwhisper cleanup modes you use for wake-word dictation and automatic recording. You can list just one. Keep translation and redaction modes separate and off this list. VoiceSwitch ignores blank entries. Omit the setting or use `null` or `[]` for the default behavior.

When the recording’s `modeName` exactly matches a listed name, VoiceSwitch compares `result` and `llmResult` in the same `meta.json`. It accepts edits to Japanese punctuation (`、`, `。`), surrounding whitespace, removal of a leading `えーと` or `ええと`, and approved spellings. Other changes restore the original transcript. Superwhisper still controls its own auto-paste.

An underlined check means VoiceSwitch kept the original in regular wake-word dictation, including when the completed rewrite was empty. Click the check or press Ctrl+Shift+F9 to open history. On Mac, click **原文をコピー**. On Windows, select the row marked **【原文】** and press Enter. Check the destination and select any incorrect text before pasting. VoiceSwitch avoids a second automatic paste because Superwhisper may already have inserted its rewrite.

If you finish a second regular dictation while the first is still processing, VoiceSwitch drops the second without saving or sending it. The Mac menu bar or a Windows tray notification asks you to repeat it once the first finishes. A check mark still refers to the first dictation. You may miss the warning if you hide the menu bar or suppress notifications.

With protection on, VoiceSwitch only accepts `llmResult` from a different or unidentified mode. A separate mode that produces only raw text will therefore leave no entry in VoiceSwitch history. VoiceSwitch also withholds delivery if the language model times out or if it sees multiple new recording folders while waiting.

For example, add `"transcriptReplacements": {"アオペン": "AoPen"}` to `dictation` to accept “Open AoPen” for “Open アオペン”. If the rewrite also drops “do not” or changes a number, VoiceSwitch keeps the original. This check ignores empty entries and never edits the transcript. On macOS, text that VoiceSwitch itself pastes also has the registered terms replaced just before the paste: the longest term wins, a replacement is not replaced again, and word boundaries are not checked. History, wake actions and routing keep the original. To give one term several spoken forms, write the whole setting as a list: `[{"before": ["スーパーウィスパー", "スーパービスパー"], "after": "superwhisper"}]`. Register only unambiguous terms. Set `"trimBracketPunctuation": true` in `dictation` (macOS only, off by default) to also drop the `、` and `。` a recognizer writes for the pauses around a bracket in that pasted text, so `(、例。)。` becomes `(例)`. It applies to every bracket, including ones the recognizer wrote; a `、` after a closing bracket stays, as in `「A」、「B」`. Set `"trimSymbolPunctuation": true` (macOS only, off by default) to drop them on both sides of any other symbol a replacement wrote: with `ダッシュ` registered as `——`, 「そう。ダッシュ、次」 becomes `そう——次`. It cannot tell a pause from a real mark, so leave it off if you register symbols such as `%` that a `、` or `。` often follows. Set `"spokenSymbols": true` (macOS only, off by default) to find registered names of symbols by their Japanese reading, so `まるかっこ` also matches 丸括弧 and 丸カッコ, and to close an open bracket when its name is said again: 「鍵かっこ、例、鍵かっこ」 becomes `「例」`. Saying 閉じ after the name still works and needs no entry of its own. Names read with fewer than four kana are matched only as registered, because they have homophones.

The top-level `maxSeconds` (sample 2.5) caps a short wake-word utterance. It is not the dictation cap.

`earlyWakeMs` enables periodic recognition during an utterance. Its first interval excludes silent preroll. Configured actions also enable gap probes. Allow a 150 ms pause after a short word that begins a longer one. A pause or comma separates a wake word from Japanese text about that word, such as `音声入力の設定`. On macOS, a gray waveform shows possible speech. A white microphone or action icon means the app accepted a wake word or shortcut and is waiting for text. An orange square shows a possible stop while the app listens for a continuation.

Optional `windows.actions` (Windows dictation mode; the Windows twin of Mac `macOS.actions`) gives a wake phrase its own URL. Each URL entry has `name`, `wakeWords`, `url`, an optional `superwhisperMode` (else `dictation.superwhisperMode`), and an optional `shortcut` (same names as `pauseShortcut`, for example `"Control+Shift+F6"`) that starts that action without the wake word. It is tried only when no default wake word matched, in config order. Its dictation is recorded like any other, and Superwhisper's result is opened as the URL's `input=` query item through `rundll32 url.dll,FileProtocolHandler`, with no pane route and no paste. URLs are checked at load like `macOS.wakeURL`; early wake probes use the default wake words and each action in config order, with the default wake keeping priority. See [config.example.windows-url.json](config.example.windows-url.json); a live hand test on Windows is still pending.

### Voice input into a configured field

Register an action with `target` under `macOS.actions` or `windows.actions`. Speak the address and the text, for example `開発用のチャットに、修正を確認しましたと入れて`. Add `送信` to request a send. The example shortcut `Control+Shift+F6` starts the addressed command without its wake phrase.

Match the exact window title and the field’s accessibility identifier. On macOS set `bundleID` and optionally `sendKey` to `Enter`, `Meta+Enter` or `Control+Enter`. On Windows set an absolute `executablePath` and optionally `sendButtonIdentifier` to the button’s automation ID. Start with a draft in an empty test field. A send requires an explicit request, a configured send operation and matching text read back from the same field. The app cannot verify acceptance by a remote service.

Optional Grok Bot message: a wake phrase can fill a Grok Bot prompt composer instead of pasting. Add an action with `inputParam: "text"` (Grok Bot prompt links read `text=`, not `input=`) under `windows` on Windows or `macOS` on Mac:

```json
"windows": {
  "actions": [
    {
      "name": "grokbot",
      "wakeWords": ["グロック", "grok bot"],
      "url": "grokbot://app/v1/prompt?id=YOUR_BOT_ID",
      "inputParam": "text"
    }
  ]
}
```

Replace `YOUR_BOT_ID` with the id at the end of the Bot menu's "Copy link"; keep your real id out of the repository. Saying `グロック` and then the message opens that Bot's composer with the message in it. It never sends: you press send, and a composer that already has text is left alone. The full example is [config.example.grokbot.json](config.example.grokbot.json), and the limits are in [docs/grokbot-message.md](docs/grokbot-message.md). On one Windows PC (2026-10-29) the prompt link left the composer empty, with and without `id`; the cause is not known.

### Webhook delivery (Windows and Mac)

Instead of opening a URL, an action can POST the dictation to a webhook. Any receiver works if it is `https://` and accepts a bearer token and `multipart/form-data`. Telling Grok Bot what to do without pressing send is one use, reached through a Cloudflare Worker (example below). An action becomes a POST when it has these keys:

- `url`: the receiver, which must be `https://`.
- `tokenEnv`: the name of the environment variable that holds the token. It is sent as `Authorization: Bearer <token>`. The token is never read from the config file. Windows: `setx <name> <token>`, then restart the tray. Mac: the variable must be in the app's environment, for example `launchctl setenv <name> <token>`, then restart the app.
- `fields` (optional): multipart field name to value. In a value, `{text}` becomes the dictation and `{recordedAtMs}` the current Unix time in milliseconds; anything else is sent as written. Without `fields`, the Pebble Index webhook's transcription-only shape is sent: `{"transcription": "{text}", "recordedAt": "{recordedAtMs}", "client": "ring"}`. A POST action does not take `inputParam`; rename the field in `fields` instead.

A Grok Bot example, with the default fields written out:

```json
{
  "name": "grokbot-webhook",
  "wakeWords": ["ボットに送信"],
  "url": "https://YOUR-WORKER.workers.dev/",
  "tokenEnv": "VOICE_SWITCH_GROKBOT_TOKEN",
  "fields": {
    "transcription": "{text}",
    "recordedAt": "{recordedAtMs}",
    "client": "ring"
  }
}
```

For another receiver, one that wants `message` and a fixed source would use `"fields": {"message": "voice: {text}", "source": "pc"}`. Only `fields` is sent: no JSON body, no other headers, no audio. A 2xx response is success; anything else is a failure and the log shows the head of the reply. There is no retry, and the request times out after 30 s. The log says `dictation delivered: post <name>`, or `dictation action <name> failed: <reason>`; the body is never logged.

### Shell command delivery (Mac)

An action can hand the dictation to a shell command instead of a URL. Put `command` where `url` would go; an action takes one or the other. `tokenEnv`, `fields`, and `inputParam` need `url` and are rejected beside `command`. The command runs through `/bin/sh -c`, so `~` and `$VAR` expand as in a shell. The dictation arrives on its stdin with no trailing newline, and stdin is closed after it. The command's stdout is discarded and its stderr goes to the log. A non-zero exit is logged as `command exited <status>: <command>`, and a delivery logs `dictation delivered: command <name>`. Windows ignores the key.

The use it was built for is reusing [keypipe](https://github.com/nekowasabi/keypipe) rules from voice, so one rule serves both the keyboard and the microphone. Give the keypipe rule a `name`, and the action calls it by that name with `--rule`. The shell stays in keypipe, written once:

```json
{
  "name": "annotate",
  "wakeWords": ["注釈"],
  "command": "/usr/local/bin/keypipe --rule annotate ${VOICE_SWITCH_APP:+--app \"$VOICE_SWITCH_APP\"}",
  "superwhisperMode": "voice_switch"
}
```

- Use an absolute path to the binary. The app's launchd `PATH` does not find `keypipe`. `--config` can be left out when keypipe's config is at its default path (`~/.config/keypipe/config.json`).
- For `superwhisperMode`, choose a mode with auto-paste off. Voice Switch checks this before handing off a command.
- `VOICE_SWITCH_APP` holds the bundle id of the app the dictation was aimed at, or is empty when it is unknown. Passing it as `--app` makes keypipe's `when.app` match the app you were in, not voice-switch. keypipe reads an empty `--app ""` as the app name `""` and does not fall back to the frontmost app, so the `${VOICE_SWITCH_APP:+...}` form leaves the flag out when the value is empty. keypipe then uses the frontmost app, which is the restored target.
- `--rule` runs the rule with that `name`, whether it has a `trigger` or a `hotkey`. The dictation reaches the rule's shell as stdin, `$1` and `KEYPIPE_INPUT`, with either `focus`. keypipe exits 2 when no rule has that name or the rule's `when` or `deny` stops it, which shows in the log as `command exited 2: <command>`.
- A keypipe `replaceInput` output has no visible effect from voice: the rewritten line goes to stdout, which is discarded. Use `output.shell`, `notify`, or `background` instead.

Any action, webhook or not, tells you it is listening by sound and HUD. With the confirmation sound on, it rings a rising two-note chime instead of dictation's single note. With `icon` on an action, the HUD shows that icon instead of the mic while it waits for text. On Windows an `.exe` gives the app's icon (for example `"%LOCALAPPDATA%\\Programs\\Grok Bot\\Grok Bot.exe"`); on Mac an `.app` does (for example `"/Applications/Grok Bot.app"`). Any other path is read as an image. A file that cannot be loaded keeps the mic.

The menu items are 一時停止 (releases the microphone), マイク, 設定ファイルを開く, ログを開く, ログイン時に起動, and 終了.

On macOS, add `"pauseWhenMicrophoneConnected": "Wireless Mic Rx"` at the top level of `config.json` and restart the app. Use the exact device name shown in the menu bar under **マイク**. Voice-switch pauses while that microphone is connected and resumes when it disconnects. If you paused by hand, voice-switch stays paused. Omit the setting or set it to `null` to disable this behavior.

On macOS, `"microphones": ["Wireless Mic Rx", "Mic-j5 WebCam JVCU435", "MacBook Proのマイク"]` at the top level of `config.json` sets the order mics are tried in, by exact device name (as the マイク menu shows it) or UID. The first one plugged in is used, then the built-in mic. Set, it replaces the マイク menu choice and its 予備マイク list; without it, pick the saved mic in the マイク menu and add fallbacks under 予備マイク. Read once at launch.

On macOS, `"ignoredMicrophones": ["Technics EAH-AZ80"]` keeps a headset as output only. While a listed mic is the system default input, voice-switch moves the default to the first plugged-in `microphones` entry, else the built-in mic, and logs `default input … is in ignoredMicrophones, moved it to …`. This changes the default input for every app. Read once at launch.

## Pane routing (tmux and Jev)

The dictation string is matched to a closed catalog from `tmux list-panes -a -F '#{pane_id}\t#{window_name}\t#{pane_title}\t#{pane_current_command}'`. On macOS the command runs through `/usr/bin/env`. On Windows it runs as `wsl.exe -e tmux ...`, so the target is tmux inside WSL. The app does not start a tmux server. If tmux fails or there is no server, nothing is sent and the failure is logged. A pane hits when any non-empty label is a case-insensitive substring of the text. Labels are the pane title, the window name, and the current command. On Linux, an allowlisted agent name found for that pane through `/proc` (`claude`, `aider`, `gemini`, `copilot`, `codex`, `devin`, `hermes`, `opencode`, `pi`, `grok`, `cursor-agent`) is a label too. Mac and Windows have no `/proc` walk, so there only title, window, and command match.

If `TYPESAFE_API_KEY` (or else `JEV_API_KEY`) is set in the app's environment, the dictation text and the pane labels (id, window, title, command, agent names) are sent to TypeSafe at `https://api.typesafe.ai/v1/systemone` (model `jev-latest`) as one choice question: which listed pane does the speaker address, or none. A Finder-launched app and the Windows tray do not see shell exports, so the variable has to be set where the app starts. The answer counts only at confidence 0.8 or higher, and only for panes already in the catalog:

- One label hit: it is sent, unless Jev confidently names a different pane or none. Then nothing is sent (`jev rejected`).
- Two or more hits: the pane Jev names is sent if it is one of the hits (`jev narrowed`). Otherwise nothing is sent.
- No hit: nothing is sent. A confident pick is logged as a suggestion only.

Without a key, after the 5 s timeout, on an HTTP error, or on an answer that is not a catalog choice, the rule is the one without Jev: send iff exactly one label hit. Jev never adds a pane the catalog does not have. The text goes out as `tmux send-keys -t <pane-id> -l -- <text>`, as argv and never through a shell, and only to an id of the form `%N`. Each dictation writes one log line like `tmux: hits=2 jev=%2@0.87 -> send %2 (jev narrowed)`. `jev=off` means no key, `jev=error` means the request or the answer failed. The key and the dictation text are never logged. The next handoff waits while the route runs.

The 0.8 floor comes from `scripts/pane_jev_probe.py`, 8 utterances against a fixed catalog: the two wrong answers had confidence 0.49 and 0.52, the right ones 0.80 to 1.00. Rerun it and read the `tmux:` log lines to recalibrate. `scripts/pane_route_proof.py` proves the rule without Jev against a private tmux server on Linux. The policy table, the label match, and the answer parser are shared between Swift and C# through `tests/parity/fixtures/pane_route.json`.

Not hand-tested: the Swift side was not compiled here, so the Mac build and a live Mac dictation are not claimed. On Windows, `wsl.exe` reaching tmux, Japanese text surviving the `wsl.exe` round trip in both directions, and a live dictation landing in a WSL pane were not run. `make win-test` covers the C# logic on WSL; the proof script covers the rule without Jev.

## Sticky paste (macOS only, opt-in)

`macOS.stickyTarget` set to `true` arms dictations started with one of `macOS.stickyWakeWords`; the default wake words keep pasting into the frontmost app. The field or tmux pane frontmost at dictation start is remembered, and the text is pasted there even if you switched apps. Return follows only for apps listed in `macOS.stickyEnterApps` (bundle IDs; a tmux pane uses its terminal's, e.g. `com.googlecode.iterm2`). The paste waits until the target is frontmost and is dropped to the clipboard if it is not, then focus returns to the app that was frontmost when delivery started. The `スティッキー貼り付け` menu item toggles the same flag and wins over the config. Default is off. Secure fields are refused, the target expires after 3 minutes, and text that cannot be pasted is left on the clipboard.

In Ghostty, WezTerm, Terminal and iTerm2, sticky paste requires one window and a unique local tmux pane. When the pane cannot be identified, including in a plain shell or a remote tmux session, the clipboard holds the text and no Return is sent.

## macrowhisper integration

[macrowhisper](https://github.com/ognistik/macrowhisper) watches Superwhisper recordings and runs insert/URL/Shortcut/shell/AppleScript actions. voice-switch does **not** reimplement that; it calls the same public CLI the [Alfred workflow](https://github.com/ognistik/macrowhisper/tree/main/alfred) uses before starting Superwhisper.

Documented CLI used here ([cli-reference](https://github.com/ognistik/macrowhisper/blob/main/docs/cli-reference.md)):

| Config field | CLI |
| --- | --- |
| `scheduleAction` | `macrowhisper --schedule-action <name>` (one-shot for the next / active recording) |
| `autoReturn` | `macrowhisper --auto-return true` (one-shot Return; mutually exclusive with schedule) |
| `activeAction` | `macrowhisper --action <name>` (persistent fallback) |
| `modeKey` | `open -g superwhisper://mode?key=…` |
| `bin` | Absolute path or name on `PATH` (default `macrowhisper`) |
| `onDictationHandoff` | Also prepare before one-breath WAV handoff (default `true` when any hook is set) |

Priority when more than one is set: `scheduleAction` > `autoReturn` > `activeAction` (macrowhisper treats schedule and auto-return as mutually exclusive).

Example: `config.example.macrowhisper.json`

```json
"macrowhisper": {
  "bin": "macrowhisper",
  "scheduleAction": "autoPaste",
  "onDictationHandoff": true
}
```

Requirements on the Mac:

1. Install macrowhisper (`brew install ognistik/formulae/macrowhisper`) and start the service (`macrowhisper --start-service`).
2. Follow macrowhisper’s Superwhisper text-input checklist (paste off, etc.).
3. Ensure `scheduleAction` / `activeAction` names exist in `~/.config/macrowhisper/macrowhisper.json` (`macrowhisper --list-actions`).

Wake-word path: prepare CLI hooks → run `command` (record toggle).  
One-breath dictation: optional prepare → open WAV in Superwhisper (macrowhisper’s watcher handles the result when configured).

## Quiet dictation (Whisper Mode)

If VoiceSwitch misses soft speech close to the microphone, set `"whisperMode": true` at the top level of `config.json`. This works for dictation on Mac and Windows. Windows command mode uses its own speech detector.

In a quiet room, VoiceSwitch lowers the threshold for speech and keeps soft consonants in the same utterance. The recording keeps its original volume. If nearby sounds trigger detection, set the option to `false` or remove it. Run `voice-switch --check a.wav` before and after the change to compare results on your own audio.

VoiceSwitch also uses the room noise level when it trims the WAV for Superwhisper. This keeps soft words on either side of louder speech. For automatic recordings, `minHandoffMs` counts soft speech and excludes the padding at both ends.

If background noise splits `入力ストップ` into two utterances, try raising the top-level `hangoverMs` from `300` to `420`. This adds 120 ms to the wait for an utterance to end.

## CLI

- `voice-switch --check a.wav` feeds files through the VAD and transcriber and prints a verdict per utterance. Windows has the same mode with SAPI; it reads PCM16 mono 16 kHz WAV only.
- `voice-switch --simulate a.wav` feeds one file through the live path instead of the microphone.

## Not on main

[PR #3](https://github.com/nekowasabi/voice-switch/pull/3) is open and not merged. This section is not current `main` behavior.

On that branch, a non-empty `llmResult` (otherwise `result`) is passed as argv, not through a shell:

```
/usr/bin/env computer-use-jev -goal <text>
```

Whitespace-only text does not start it. The app does not wait for it to exit. A non-zero status is logged. The branch does not pass `-key`. `TYPESAFE_API_KEY` is not written in source or in config. If the CLI reads a key, it reads that environment variable. This repo does not contain a key value.

A successful Mac build of that branch is not claimed here. It is also not claimed that superwhisper stops pasting after the focus change on that branch.

## Quick start (Windows / WSL)

```sh
export PC=wsl
make win-verify   # no SDK required
make              # build, test, publish to ./release
```

For a Windows-local validation folder from WSL, pass the destination explicitly:

```sh
RELEASE_DIR=/mnt/c/temp/voice-switch-validation make win-publish
cp config.example.windows.json /mnt/c/temp/voice-switch-validation/config.dictation.json
```

`win-publish` creates `config.json` only when it is missing, from the dictation-mode sample. An existing `config.json` is never overwritten.

Windows diagnostics that do not require external app launch:

```text
voice-switch.exe --self-test
voice-switch.exe --recognizers
voice-switch.exe --check-device
voice-switch.exe --check a.wav b.wav
voice-switch.exe --config config.dictation.json --input-wav fixture.wav
voice-switch.exe --config config.dictation.json --input-wav fixture.wav --output-dir out --input-wav-fast
```

`--check-device`, `--dry-run --listen-seconds`, and resident runs can open the live microphone. They are not part of the synthetic validation path below.

Windows SAPI root cause fixed: PowerShell 5 was treating the configured phrase JSON array as one object, which built one concatenated grammar phrase. Native verification recognized `音声入力` through the compiled production script and matched `run-command` / `wake`; the simulated old parsing bug produced no recognized phrase before timeout. The restart-key, diagnostic-drain, double-dispose, and `ExpandPath` review findings are separate follow-ups.

Windows dictation is selected by the `dictation` block, which `config.example.windows.json` includes. The synthetic WAV path is validated without a microphone. The live microphone capture and Superwhisper file-intake handoff remain user-validation-held. When the handoff path is used: it writes `<id>.wav` under `%LOCALAPPDATA%\voice-switch\dictation-handoffs` and launches `Superwhisper.exe superwhisper://file//<path>`. Like macOS it then polls `dictation.recordingsDir` (default `%LOCALAPPDATA%\com.superwhisper.app\recordings`) for up to 30 s for a run whose `meta.json` has `llmResult` or `result`, logs the length, and deletes the WAV. With no result it logs the path and keeps the WAV. Files in that directory older than 10 minutes are deleted when the handoff is created. One handoff runs at a time: a dictation that ends while one is in flight is dropped with `dictation dropped: previous one still in flight`, and the runtime keeps listening. Superwhisper only takes plain ASCII paths, so with a non-ASCII or spaced profile name the WAV folder falls back to its 8.3 short name, then to a per-user folder under `%ProgramData%\voice-switch` that only that user can open. While a dictation is open, the tray also borrows Superwhisper's finish and cancel keys through a low-level keyboard hook. It reads `toggleRecordingShortcut` and `cancelRecordingShortcut` from `%LOCALAPPDATA%\com.superwhisper.app\preferences.json` and falls back to Ctrl+Space and Esc. A top-center HUD shows a microphone (speak), a red pulsing dot (recording), a spinning arc (Superwhisper is working on it), then a green check (result, 1.5 s) or a red cross (no result, 3 s), like the macOS HUD. Both HUDs draw the same vector glyphs rather than emoji. The phase also goes to the log as `dictation phase: X`. The tray menu item 効果音 toggles a sound that rings when a stop word or the finish key ends the recording, just before the Superwhisper handoff (registry `HKCU\Software\voice-switch` `ConfirmationSound`, default off) and the VAD ignores audio for 600 ms after it. After handoff, for 2 s and only while Superwhisper is in front, the window that was in front at wake is brought back. Hand test on Windows is still needed for: live microphone wake, Ctrl+Space finish and Esc cancel, focus restore, the 効果音 sound, and real Superwhisper intake and paste. Those are covered only by compile and tests with fakes. Known deviations: keys typed into an elevated (admin) window bypass the hook (UIPI), the WAV is kept on `NoResult` where macOS deletes it, and Alt or Win chords are not specially handled.

HUD は前面アプリの画面上中央に表示します。前面ウィンドウを取得できない場合はカーソルの画面に表示します。Windows の2画面で配置・フォーカス維持・非表示を検証済みです。検証には `dotnet run --project tests/windows/HUDScreenProbe -c Release` を使います。Windows と2画面が必要です。

Synthetic Windows dictation uses `--input-wav PATH` with strict PCM16 mono 16 kHz WAV input and no microphone fallback. The default pace is 480 samples every 30 ms; add `--input-wav-fast` for structural tests. Without `--output-dir`, synthetic input is a dry-run and never launches an external app. With `--output-dir PATH`, voice-switch records body WAV files and JSON source range/hash metadata locally through the production encoder; this is a record-only validation adapter, not a Superwhisper integration. DSP, when enabled, affects only the local SAPI analysis/control lane. The original PCM, including its noise, is still used for emitted body WAV and handoff.

Stop-boundary validation passed 20/20 expanded clean strict standalone-stop checks, 20/20 body-tail checks, and 2/2 independent full-body checks. The known low-onset limit remains: 16/20 very-low stop-onset cases retain 0.375-15 ms of source audio so quiet body audio is not over-trimmed. The default endpoint stays lexical and does not move to `Source.Start`.

`voice-switch.exe` is one app. Launched with no arguments, or with only `--config PATH`, it starts as a tray app and listens right away in command mode or dictation mode, whichever the config selects. `--paused` starts the tray without opening the microphone. Diagnostic flags such as `--self-test` run in the terminal instead. The tray supports record-only synthetic `--input-wav PATH --record-only DIR` and prevents duplicate tray instances for the same Windows user plus canonical config path. The tray and a terminal `--listen-seconds` run own their capture lifecycles separately, so do not run both against the same capture at the same time. Logs go to `%LOCALAPPDATA%\voice-switch\voice-switch.log`.

The tray follows the macOS menu bar app. Its icon is a microphone while listening and a struck-through one otherwise. The menu is 状態, 再開, 一時停止, マイク (the dictation input device, saved by name; the run restarts on a change, an unplug, or a new Windows default), 設定ファイルを開く, 設定を再読み込み, ログを開く, 効果音, ログイン時に起動 (`HKCU\...\CurrentVersion\Run`), 直近のエラー, and 終了. Dictation mode reloads the config file between utterances like macOS. A wake word is ignored while a process named in `skipWhileMicInUseBy` (sample `Superwhisper`) has an active capture session, and dictation is skipped while the window in front belongs to an executable in `dictation.excludeProcessNames`. A wake word that SAPI hears as a near-homophone (音声 as 温泉 or 温水) still opens the wait, because kana readings are compared as well as text; `BUILD.md` has the rule and the log lines. Every PowerShell recognizer child dies with `voice-switch.exe`.

Generate synthetic fixtures using the checked-in generator, then run record-only dictation validation:

```powershell
pwsh -File tests\windows\compose-fixtures.ps1 -OutputDir C:\temp\voice-switch-fixtures
dotnet run --project tests/windows/SyntheticDictationRuntimeHarness/SyntheticDictationRuntimeHarness.csproj -c Release -- --config C:\temp\voice-switch-validation\config.dictation.json --wav C:\temp\voice-switch-fixtures\wake-body-separate-stop-clean.wav --output-dir C:\temp\voice-switch-runtime-out --evidence C:\temp\voice-switch-runtime-out\evidence.json
```

Native tray validation after an isolated publish requires PowerShell 7+:

```powershell
pwsh -File tests\windows\run-tray-host.ps1 -ReleaseDir C:\temp\voice-switch-validation -OutputRoot C:\temp\voice-switch-tray-runs
```

Manual tray smoke commands use the same record-only path. Start the host in one PowerShell window:

```powershell
$build='C:\temp\voice-switch-validation'
$fixtures='C:\temp\voice-switch-fixtures'
$out='C:\temp\voice-switch-tray-record-only'
& "$build\voice-switch.exe" --config "$build\config.dictation.json" --paused --input-wav "$fixtures\consecutive-sessions-clean.wav" --record-only $out
```

Then run IPC commands in another PowerShell window. `--paused` keeps the host Paused, then `start`, `pause`, `start`, and `quit` exercise Start, Pause, Resume, and Quit without external app handoff:

```powershell
$build='C:\temp\voice-switch-validation'
& "$build\voice-switch.exe" --config "$build\config.dictation.json" --tray-command status
& "$build\voice-switch.exe" --config "$build\config.dictation.json" --tray-command start
& "$build\voice-switch.exe" --config "$build\config.dictation.json" --tray-command pause
& "$build\voice-switch.exe" --config "$build\config.dictation.json" --tray-command start
& "$build\voice-switch.exe" --config "$build\config.dictation.json" --tray-command quit
```

Windows command mode dispatches configured custom stop commands only when `stopCommand` is an operator-supplied idempotent stop command. Missing `stopCommand` and the older Superwhisper record toggle sample are suppressed. That is distinct from the dictation runtime, which has session-gated stop handling. See [Windows feature parity audit](./docs/windows-feature-parity.md), [Windows DSP evaluation method](./docs/windows-dsp-evaluation-method.md), and [Windows DSP evaluation results 2026-10-03](./docs/windows-dsp-evaluation-results-20261003.md) for the current limits.

Do not run CLI and tray concurrent capture. The default sample now runs live microphone capture and Superwhisper file intake, but neither has been confirmed by a hand test on Windows yet. The external app path may involve clipboard, selected text, active-application context, and focus behavior, so future validation must check those boundaries directly. A `Transcribed` handoff means Superwhisper wrote a result, not that the paste landed. A `NoResult` WAV is kept for manual recovery until the 10 minute sweep.


## No-wake-word recording (experimental)

`dictation.noWakeWord` provides independent `followup`, `autoIdle`, and `relaxedReadingDistance2` switches. All default to false. Mac also requires `dictation.superwhisperMode`.

Automatically started recordings go to in-memory history only. When `dictation.superwhisperMode` names a mode with `autoPaste: false`, they are transcribed by Superwhisper in that mode; otherwise they are transcribed locally. The immediate dictation path keeps them in history. If macOS journal triage is enabled, the background classifier sends the fields listed above to Jev and can send confirmed requests to configured destinations. Escape remains available to the foreground app. A stop word or finish key ends an automatic recording as an explicit dictation, which can paste into the foreground app. A wake word or start shortcut replaces the automatic recording with a fresh one. In-memory history retains up to 50 entries for 30 minutes and clears on exit. The journal stays on disk.

- Ctrl+Shift+F10 starts a manual recording
- Ctrl+Shift+F9 or a HUD click opens history
- On Windows, Ctrl+Shift+F8 labels the latest missed recognition
- `pauseShortcut` in config.json (e.g. `"Control+Shift+F7"`) toggles pause and resume; absent registers nothing. Modifiers: `Control`, `Shift`, `Alt` (Option on Mac), `Meta` (Command on Mac, Win on Windows). Keys: `KeyA`–`KeyZ`, `Digit0`–`Digit9`, `F1`–`F12` (`F24` on Windows), `Space`, `Escape`, `Enter`, `Tab`, `Backspace`. It is read at launch only, so restart the app after changing it
- macOS: `"pauseDuringMeet": true` pauses listening while Chrome or Edge holds the microphone (a Google Meet call) and resumes when it lets go, unless you paused by hand. Any microphone use by those browsers counts. Absent or `false` turns it off. Read at launch only

Wake-word and Ctrl+Shift+F10 recordings leave pasting to Superwhisper and keep a copy in history. The HUD shows an underlined check for automatic recordings and for regular wake-word dictations where VoiceSwitch kept the original after a rewrite.

### Automatic recording filters

An automatic recording passes three checks before Superwhisper opens. Wake-word and Ctrl+Shift+F10 recordings skip them.

1. Its active (non-quiet) span is at least `noWakeWord.minHandoffMs` long (default 500 ms). Otherwise the log says `dictation dropped: automatic audio shorter than minHandoffMs`.
2. Silero VAD detects voice in at least two 32 ms windows on macOS or one on Windows. Otherwise the log says `dictation dropped: automatic audio had no speech`.
3. Two recognizers transcribe it, and after removing standalone pure-filler, breath, and cough transcripts, the two texts share at least 3 characters in order. The Mac uses Apple Speech and `speech.cpp` (`parakeet-tdt_ctc-0.6b-ja-dialogue`, falling back to Whisper large-v3-turbo when `speech` is not installed); Windows uses `parakeet-tdt_ctc-0.6b-ja-dialogue` and Qwen3-ASR 0.6B through [speech.cpp](https://github.com/nyosegawa/speech.cpp) (see BUILD.md). Each recognizer invents its own words for a cough, while spoken words come out the same from both. A cough or pure filler fails it with `dictation agreement: shared=<n>` then `dictation dropped: automatic audio had no agreed words`. Until the recognizers agree, the HUD does not show recording, so a cough no longer flashes it; a recording that agreed while it was recorded skips the check at the end.

Short replies such as うん or はい can also be dropped by the third check. On macOS, an automatic recording that overlaps detected playback requires both speech and word checks to pass, even if playback stops before handoff. An unavailable live word check is retried at the end. For recordings without detected playback, and on Windows, an unavailable check is logged and skipped. `voice-switch --check a.wav` prints `voiced=` and `agreed=` with both transcripts on stderr, to see why a file would be kept or dropped.

Mac native build and runtime are unverified. Audio, permission, UI, and real-world accuracy checks are still required. Read the [implementation and settings](docs/no-wake-word/implementation.md), [native checklist](docs/no-wake-word/native-validation.md), and [acceptance gates](docs/wake-acceptance.md) before enabling this feature.
