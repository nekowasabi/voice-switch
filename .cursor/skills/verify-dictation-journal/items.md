# Journal verification items

Source: https://github.com/nekowasabi/voice-switch/issues/49

Each id is one mechanical check. The harness prints `PASS <id>` or `FAIL <id>`. `SKIP swift-harness`, `SKIP windows-acl` and `SKIP wsl-share` are the only allowed skips, on a host that cannot run them.

Normative record. One JSON object per line, UTF-8, no BOM, `\n` only. Keys always present, in this order. `delivery`, `focusApp` and `taskchute` are JSON `null` when unknown. They are never omitted on a line this version writes. Old lines stay as they were. Do not rewrite them.

```json
{"id":"00000000-0000-0000-0000-000000000000","timestamp":"2026-10-24T14:24:00.0000000+09:00","text":"メモ","origin":"ウェイク","delivery":"paste","endReason":"Silence","recordingSeconds":1.25,"schemaVersion":1,"focusApp":{"name":"Ghostty","bundleId":"com.mitchellh.ghostty","exe":null,"pid":4242},"taskchute":{"name":"メール","id":"abc","startedAt":"2026-10-30T09:00:00+09:00","source":"file","readAt":"2026-10-24T14:24:00.0000000+09:00"}}
```

- `id` is the history entry id, lowercase `8-4-4-4-12`.
- `timestamp` is ISO 8601 with a timezone. A numeric offset or `Z` both qualify. Production stamps local time with its offset.
- `origin` is `自動`, `ウェイク`, or `手動`.
- `delivery` is `paste`, `sticky`, `pane`, `action`, or `history`: where the handoff meant to send the text. JSON `null` when nothing was noted. `scripts/journal_triage.py` lists only `history`, null, and rows without the key.
- `endReason` is the key for 終了理由. The issue does not name this key. The value is the finish token the caller already has (`Silence`, `FinishCommand`, `StandaloneStop`, `MaximumDuration`, or the same strings the session log already uses), or JSON `null` when Add was not given one. Do not add a `FinishReason` case for the journal.
- `recordingSeconds` is the key for 録音秒数. The issue does not name this key. The value is a JSON number of seconds, or JSON `null` when Add was not given one.
- `schemaVersion` stays the integer `1`. `delivery`, `focusApp` and `taskchute` were added later and are additive. A reader that looks up keys by name still accepts a line. Nothing in this repo branches on the integer. Old lines may lack these keys. New lines always have them. That presence is the marker. Do not bump the integer, and do not rewrite old lines to add nulls.
- `focusApp` is JSON `null`, or an object with keys `name`, `bundleId`, `exe`, `pid` in that order. `name`, `bundleId`, and `exe` are strings or JSON `null`. `pid` is a positive JSON number or JSON `null`. `pid` of 0 or less is stored as JSON `null`. If all four values are null, store JSON `null` for `focusApp`, not an object of nulls. Mac fills `name` from `localizedName` and `bundleId` from `bundleIdentifier`, and leaves `exe` null. Windows fills `name` and `exe` from `Process.ProcessName` (no directory, and no `.exe` suffix added) and leaves `bundleId` null. There is no window title and no full executable path.
- `taskchute` is JSON `null`, or an object with keys `name`, `id`, `startedAt`, `source`, `readAt` in that order. `source` is the string `file`. `readAt` is the same string as `timestamp` on that line. `name` and `id` are strings or JSON `null`. `startedAt` is the file's string copied unchanged, or JSON `null`. Write the object only when `name` or `id` is a non-empty string. A numeric JSON `id` is stored as its decimal string.

The daily file name is the calendar date of that timestamp in its own offset (`2026-10-23T23:30:00+09:00` → `2026-10-23.jsonl`, `2026-10-23T16:00:00Z` → `2026-10-23.jsonl`).

## Items

- id: history-hook
  spec: 永続ジャーナルは短期履歴に入った発話を、DictationHistory への追加時点で追記する。終了理由の状態機械は変えない。
  pass: A successful Add writes one new JSONL line whose id and text are the arguments. The line is readable from a second file handle before Add returns. The write runs inside `DictationHistory.Add` and `DictationHistory.add`. A line written from `DictationSession.Finish`, from a `FinishReason` transition, or only from the handoff before Add fails this item. Do not add finish states. Issue #48 owns that state machine.

- id: rejected-add-skips-journal
  spec: 履歴に入らなかった発話はジャーナルにも入らない。
  pass: Blank text, text over 100_000 chars, a duplicate id, a stale expectedGeneration, and an automatic transcript the policy rejects all return false and add zero bytes.

- id: memory-bounds
  spec: 短期履歴は現行のまま。メモリ内 30 分・最大 50 件。
  pass: A history built with the production defaults reports capacity 50 and retention of 30 minutes. Evicting past capacity or past retention removes the in-memory entry only.

- id: memory-clear-keeps-journal
  spec: 保存した発話はデバイス上に残る。メモリの消去では消えない。
  pass: Clear() removes the in-memory entry and leaves the JSONL bytes unchanged.

- id: memory-evict-keeps-journal
  spec: 30 分経過または 50 件超過でメモリから消えても、ジャーナルの行は残る。
  pass: After retention prune or capacity eviction, the previously appended line is still byte-identical.

- id: daily-file
  spec: ディレクトリ指定なら日単位ファイル。ファイル名は 2026-10-23.jsonl の形。
  pass: Two timestamps on different offset-dates create two files. Two timestamps on the same offset-date append to one file.

- id: single-file
  spec: パスが .jsonl で終わる場合は単一ファイルへの追記。
  pass: A path ending in `.jsonl` (any case) appends to that file and creates no dated sibling. A path that does not end in `.jsonl` is a directory.

- id: fields
  spec: 項目は id、timestamp（ISO 8601、タイムゾーンつき）、text、origin、delivery、終了理由、録音秒数、schemaVersion、focusApp、taskchute。
  pass: The line has exactly those ten keys, in the order of the normative record. timestamp matches an ISO 8601 instant with `Z` or a numeric offset. schemaVersion is 1. focusApp and taskchute are present. Each is JSON null or the object defined above. A text containing a quote and a newline round-trips as one physical line.

- id: delivery-noted
  spec: 追記時に決まっている配送先を行に残す。
  pass: After `JournalNotes.Note(id, delivery: …)` and a later note without a delivery, Add writes that delivery in lower case. Without a note it writes JSON null.

- id: journal-contract
  spec: 書き手が残した行を、振り分けの読み手が読める。
  pass: Rows written by the C# writer for tests/journal/contract.json are listed by `scripts/journal_triage.py` exactly when the table says.

- id: origin-automatic
  spec: origin は自動／ウェイク／手動。
  pass: A non-strict WakeOrigin and manual false writes `自動`.

- id: origin-wake
  spec: origin は自動／ウェイク／手動。
  pass: A strict WakeOrigin and manual false writes `ウェイク`.

- id: origin-manual
  spec: origin は自動／ウェイク／手動。手動はホットキー開始。
  pass: Add with manual true writes `手動` even when `WakeOrigin.rule` is strict. A hotkey utterance that reaches history is `手動` because the Mac and Windows paths that log `dictation session: manual-hotkey` pass manual true into Add. The proof calls Add. It does not read a `Manual` property on `DictationAudio`, and it does not require a new `FinishReason`.

- id: expand-tilde
  spec: ~ の展開は recordingsDir と同様。
  pass: `~/Documents/voice-switch/journal` expands with the same home rule as `WindowsPaths.ExpandPath` and Swift `Platform.expandPath`.

- id: expand-localappdata
  spec: %LOCALAPPDATA% の展開は recordingsDir と同様。
  pass: `%LOCALAPPDATA%\voice-switch\journal` expands with `WindowsPaths.ExpandPath`. The Swift build is macOS only and has no `%VAR%` expansion.

- id: default-mac
  spec: 既定は ~/Library/Application Support/voice-switch/journal/
  pass: A null journalDir on the Mac resolver expands to that path under the home directory.

- id: default-windows
  spec: 既定は %LOCALAPPDATA%\voice-switch\journal\
  pass: A null journalDir on the Windows resolver expands to that path.

- id: invalid-fallback
  spec: パスが不正ならログに残し、既定の保存先にフォールバックする。設定の読み込みは成功する。
  pass: A parsed `journalDir` that is empty, still contains `%UNSET%`, has an invalid character, or is a directory path whose leaf is an existing file does not throw from config load. The writer logs a line containing `dictation journal:` and `using default`, and the record is written under the OS default directory. A previously loaded custom directory is not kept. Rejecting that path inside `ConfigLoader` fails this item, because a load error keeps the previous config instead.

- id: unwritable-fallback
  spec: 書き込み不可ならログに残し、既定の保存先にフォールバックする。設定の読み込みは成功する。
  pass: A parent that cannot be created (the parent path is a file) does not throw from config load. The writer logs a line containing `dictation journal:` and `using default`, and the record is written under the OS default directory. A previously loaded custom directory is not kept.

- id: reload-keeps-config
  spec: 不正な再読込で前の有効な設定を維持する。解析できた悪い journalDir のフォールバックとは別である。
  pass: Load a config whose `journalDir` is a writable custom directory and append one line there. Replace the file with JSON that `ConfigLoader` rejects. Reload keeps that custom directory, the log contains `config reload failed, keeping previous`, and the next append still goes there. A later file that parses with a different `journalDir` appends there. A parsed `journalDir` that is only an unusable path does not take this branch. That case is `invalid-fallback` and `unwritable-fallback`. Reading the catch text is not a pass. The Swift file follows the same rule when `swift-harness` runs.

- id: no-symlink
  spec: mode 復元ストアの流儀。リンク先へは書かない。
  pass: When the resolved directory or the `.jsonl` file is a symlink, the writer logs and falls back to the default. It does not create the target through the link.

- id: perms-unix
  spec: ディレクトリ 0700／ファイル 0600。
  pass: On a non-Windows host the journal directory mode is 0700 and the JSONL file mode is 0600, including when the file already existed as 0644. The check uses `stat` mode bits, not the requested creation mode alone.

- id: perms-leaf-only
  spec: 0700 はジャーナルのディレクトリに掛ける。親を巻き込みすぎない。
  pass: Creating `<root>/journal` sets 0700 on `journal` only. `<root>` stays whatever it was (the test creates it as 0755).

- id: windows-acl
  spec: Windows は mode 復元ストアと同じく、現在ユーザーだけの ACL。
  pass: On Windows, the directory DACL is protected and grants the current user full control without inherited rules. Any other host prints `SKIP windows-acl`.

- id: wsl-share
  spec: Windows の権限を付けられない保存先（\\wsl.localhost）でも発話を書く。
  pass: On Windows with `VOICE_SWITCH_JOURNAL_WSL_DIR` set, two appends land in that share, the missing ACL is logged once, and nothing falls back to the default. Otherwise the harness prints `SKIP wsl-share`.

- id: append-only
  spec: JSONL は末尾追記だけ。アプリが落ちても既存分が壊れない。原文は書き換えない。
  pass: After a second append, the first line's bytes are unchanged and the file length grew by the new line only. A partial trailing fragment left from a simulated crash stays in place and the next append adds a complete line after it. Parsing complete lines still yields the first record.

- id: flush-visible
  spec: Add が戻った時点で、別ハンドルから既存行が読める。
  pass: The writer flushes before Add returns. A second FileStream opened after Add sees the new line while the writer object is still alive.

- id: immutable-text
  spec: 原文は不変。加工は別ファイル。この Issue は派生データを書かない。
  pass: The journal type has no method that replaces a record's text. Delete-by-id rewrites the file only by dropping lines, and every surviving line is byte-identical.

- id: delete-day
  spec: 日単位の削除。
  pass: DeleteDay("yyyy-MM-dd") removes that offset-date's records. In directory mode the day's file is gone. In single-file mode only those lines are removed. Other days' lines stay byte-identical. An unknown day removes nothing and returns 0.

- id: delete-entry
  spec: 件単位の削除。
  pass: DeleteEntry(id) removes that one line. Other lines stay byte-identical. A missing id returns false and does not change the file bytes.

- id: text-only
  spec: テキストのみ。音声ファイルは残さない。
  pass: The JSON object has no audio, path, or sample field. After Add, the journal directory contains only `.jsonl` files (and no `.wav`).

- id: journal-failure-isolated
  spec: ジャーナルに書けなくても、短期履歴への追加そのものは成功する。
  pass: When the configured path and the default path both refuse writes, Add still returns true and Snapshot contains the text.

- id: examples-readme
  spec: config.example と README を更新する。
  pass: Every `config.example*.json` that already contains a `dictation` object contains `journalDir`. `config.example.macos-url.json` has no `dictation` block and must not gain one. `README.md` and `README_ja.md` mention `dictation.journalDir`, both default directories, `.jsonl` single-file mode, fallback, 0700/0600, and day/entry deletion. They say there is no viewer.

- id: no-ui
  spec: 閲覧 UI は作らない。
  pass: The journal sources do not reference `Windows.Forms`, `NSWindow`, `HistoryWindow`, or a new menu title. No file named `*Journal*Window*` exists.

- id: both-sources
  spec: Mac と Windows の両方。
  pass: `Sources/voice-switch/DictationJournal.swift` and `dotnet/VoiceSwitch.Windows.Core/DictationJournal.cs` both contain `自動`, `ウェイク`, `手動`, and `schemaVersion`. Swift `DictationHistory.add` calls the journal. C# `DictationHistory.Add` calls the journal.

- id: swift-harness
  spec: Mac 側の同じ規則を swiftc で実行する。
  pass: When `swiftc` exists, the Swift harness prints the same PASS ids for path expansion, append, fallback, permissions, deletion, and `reload-keeps-config`. When `swiftc` is absent, the C# harness prints `SKIP swift-harness` and this is not a pass. It also prints three ids of its own: `delivery-note` (the Swift side of `delivery-noted`), `delete-entry-raw-bytes` (deleting next to CRLF lines and a line cut inside a UTF-8 sequence keeps their bytes), and `task-crlf` (the first name in a CRLF task file). The new context ids are proved by the C# harness. This host does not execute NSWorkspace or a Windows foreground window.

- id: focus-app-shape
  spec: 受け付けた行に、入力開始時のアプリ識別子を書く。ウィンドウタイトルは書かない。
  pass: `DictationHistory.Add` with an explicit focus snapshot writes `focusApp` with keys `name`, `bundleId`, `exe`, `pid` in that order. A Mac snapshot (`Ghostty`, `com.mitchellh.ghostty`, exe null, pid 4242) and a Windows snapshot (`WindowsTerminal`, bundleId null, exe `WindowsTerminal`, pid 9001) both round-trip. The line has no property named `title`, `windowTitle`, or `path`. An `exe` value contains neither `/` nor `\`. `DictationJournal.swift` contains the same four key strings. `schemaVersion` on the line is 1.

- id: focus-app-null
  spec: アプリが取れなければ focusApp は null。キーは残す。
  pass: Add with no focus argument and no noted focus writes the key `focusApp` with JSON null. Add still returns true. A snapshot whose name, bundleId, exe, and pid are all null is stored as JSON null, not an object of nulls. pid 0 is stored as null.

- id: focus-app-at-start
  spec: 追記時の前面アプリではなく、開始時に控えた識別子を書く。
  pass: `JournalNotes.Note(id, focus: Ghostty)` then `JournalNotes.Note(id, endReason: "Silence")` without a focus, then Add with no focus argument, writes Ghostty and endReason Silence. The later note must not clear the focus. Add with an explicit Windows snapshot after a Ghostty note writes the Windows snapshot. The argument wins. `DictationHistory.Add` and `DictationJournal.Append` do not read the live foreground app.

- id: focus-wired-at-start
  spec: Mac は Dictation.target、Windows はセッション開始時の hwnd を控え、貼り付け先の取り直しは記録しない。
  pass: In `MacApp.swift`, `submit` contains `DictationJournal.note` and `d.target`. `DictationJournal.swift` contains `localizedName` and `bundleIdentifier`, and does not contain `frontmostApplication`. The automatic `handoff` that passes `NSWorkspace.shared.frontmostApplication` is the paste target. It is not the value stored on the journal note. In `DictationRuntime.cs`, `JournalNotes.Note` records the process for `target = foregroundWindow()` (wake) and for both `target = window` assignments (automatic start and the manual hotkey) before any later `foregroundWindow()` call. `ResetSession`'s `target = 0` does not note an app. `Submit` may still assign `audio = audio with { Target = foregroundWindow() }` for an automatic session, and that call is not an argument to `JournalNotes.Note`. The noted process comes from `ProcessOfWindow` / `Process.ProcessName` and the pid. It does not read `MainModule` or a window title. `DictationHistory.cs` and `DictationJournal.cs` contain neither `GetForegroundWindow` nor `frontmostApplication`.

- id: task-unset-null
  spec: journalTaskFile が無ければ taskchute は null。tcc2 は呼ばない。
  pass: Open without a task path, then Add, writes the key `taskchute` with JSON null. Add returns true. `DictationJournal.cs`, `DictationJournal.swift`, `DictationHistory.cs`, and `WakeSafety.swift` do not contain `tcc2`. `DictationJournal.swift` does contain `taskchute` and `journalTaskFile`. The test does not start a process.

- id: task-json-file
  spec: JSON の name、id、startedAt を読み、source と readAt を付ける。
  pass: A file `{"id":12,"name":"メール","startedAt":"2026-10-30T09:00:00+09:00"}` writes `taskchute` with keys `name`, `id`, `startedAt`, `source`, `readAt` in that order. `name` is `メール`, `id` is the string `12`, `startedAt` is that timestamp copied unchanged, `source` is `file`, and `readAt` is equal to the line's `timestamp`. Extra JSON keys are ignored. A string id is kept as that string.

- id: task-plain-file
  spec: JSON でなければ、最初の非空行が name。
  pass: A file whose first lines are blank and whose first non-empty line is `メール`, with another line after it, writes name `メール`, id null, startedAt null, source `file`, and readAt equal to `timestamp`. The second line is not in the object.

- id: task-missing-file
  spec: ファイルが無くても Add は成功し、taskchute は null。
  pass: A configured path that does not exist writes `taskchute` null. Add returns true. The history snapshot contains the text. No exception leaves Add.

- id: task-oversize
  spec: 4096 バイトを超えたファイルは読まず null。
  pass: A file of 4096 bytes whose text is a plain name is accepted and that name is stored. A file of 4097 bytes writes `taskchute` null. Add returns true. The cap is the constant 4096 on both platforms.

- id: task-bad-json
  spec: `{` で始まるが JSON として読めなければ null。その本文を name にしない。
  pass: `{not json` and `{` and `{}` and `{"startedAt":"2026-10-30T09:00:00+09:00"}` each write `taskchute` null. None of those bodies appear as a name. A JSON object with a non-empty name and a non-string startedAt writes the name and startedAt null.

- id: task-expand-path
  spec: ~ と %LOCALAPPDATA% は journalDir と同じ展開。
  pass: `~/task.txt` and `%LOCALAPPDATA%\task.txt` are expanded with `WindowsPaths.ExpandPath` and Swift `Platform.expandPath`. The name is read from the expanded path. `VoiceSwitchConfig.cs` declares `JournalTaskFile`. `Config.swift` declares `journalTaskFile`. A path that still contains `%UNSET%` after expansion, or that fails to expand, leaves the journal directory alone and writes `taskchute` null.

- id: task-failure-isolated
  spec: タスクファイルが読めなくても、短期履歴への追加は成功する。
  pass: When the task path is a directory, Add returns true, the snapshot contains the text, the JSONL line exists, and `taskchute` is null. The journal directory is still the one `journalDir` selected.

- id: task-reload
  spec: 再読込でタスクファイルのパスは追従する。壊れた再読込は前のパスを残す。
  pass: `JournaledConfig.LoadInitial` and `ReloadIfChanged` both pass `JournalTaskFile` into `DictationJournal.Open`. A valid reload that points `journalTaskFile` at a second file uses that file on the next Add. Invalid JSON keeps the previous task path, and the next Add still reads it. The journal directory does not change because the task path changed. Swift `bind` takes the same key.

- id: examples-task-file
  spec: 見本と README に journalTaskFile を書く。grokbot の見本には journalDir も足す。
  pass: Every `config.example*.json` that contains a `dictation` object contains `journalTaskFile`. `config.example.macos-url.json` contains neither `dictation` nor `journalTaskFile`. `config.example.grokbot.json` contains `journalDir` (this was the pre-existing `examples-readme` failure). `README.md` and `README_ja.md` each contain `dictation.journalTaskFile`. The sample value is JSON null, not a machine-specific cache path.
