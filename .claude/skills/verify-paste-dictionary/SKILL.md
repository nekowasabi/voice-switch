---
name: verify-paste-dictionary
description: Prove in the real macOS voice-switch binary that dictation.transcriptReplacements is applied to the pasted text only - the document gets the replaced text while the journal, the delivery decision and the sticky Return use the spoken text. Use when a change touches replaceForPaste, approvedReplacements, deliverWithoutAutoPaste, deliverSticky, transcribeToHistory, pasteDictation, PasteRules or withoutSpokenStop, or when a registered word is reported as not replaced (or replaced where it should not be).
---

# verify-paste-dictionary

`verify.py` feeds synthetic speech to the built binary with `--simulate` and reads what landed in a TextEdit document of its own. It uses neither the microphone nor the speaker.

```sh
V=.claude/skills/verify-paste-dictionary/verify.py   # from the repo root
```

## Launch

`$V build` runs `swift build -c release` into `.build/`. It does not install or restart the user's VoiceSwitch.app. There is no server to keep: each case starts one `--simulate` process, which exits by itself after 40 s. Ready means `$V doctor` exits 0.

## Doctor

`$V doctor` is read-only. It checks that the screen is unlocked, the binary, the Kyoko voice, Superwhisper, the two kinds of Superwhisper mode the cases need, and that TextEdit answers AppleScript. It does not check that the binary is newer than the sources, so build first. The terminal needs the Accessibility permission; without it the log says `paste: refused trusted=false`.

## Drive

`$V drive [paste] [sticky] [paste-local] [sticky-local]` runs the named cases, or all four (about 3 minutes). The exit code is 0 for all PASS, 1 for any FAIL, 2 when a case was inconclusive (the speech was misheard, or another path ran).

TextEdit comes to the front and the user must not type, so tell the user first. Each case waits for 15 s without input and gives up after 5 minutes. `paste` and `sticky` send one synthetic recording to the user's Superwhisper. The `-local` cases never open it. Run one drive at a time, and not while the user is dictating: the Superwhisper mode is shared.

Rules without the app: `sh tests/macos/PasteReplacement/run.sh` and `sh tests/macos/SpokenStop/run.sh` (both also in `tests/check.sh`). What to run for which change is in [features/README.md](features/README.md).

## Evidence

`~/Library/Caches/voice-switch-verify/evidence/paste-dictionary-<time>/<case>/` keeps `result.json` (spoken text, wanted text, document text, delivery), `journal.jsonl`, `stdout.txt`, `config.json` and `input.aiff`. A pass needs all of these together:

- the document equals the replaced text exactly, and the journal row has the spoken text;
- the journal's `delivery` is `paste` or `sticky`;
- the log line that only this path writes is there once.

`paste` and `sticky` write the dictionary as a list with several `before` forms, the `-local` cases as an object. The test dictionary makes the longest key matter, would show a second pass, and inserts an unbalanced 「. A Return decided on the replaced text would be cancelled by it, so the sticky cases also require the newline.

## Cleanup

Nothing to run. Each case closes its document unsaved, quits TextEdit only if it was not running, brings the previous app back, and stops its own process. Evidence stays; delete its folder when it is no longer needed.
