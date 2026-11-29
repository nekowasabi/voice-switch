# Text put in a tmux pane is not listed as a triage request

When a wake-word dictation names a tmux pane (its window, title, command, or agent name appears in the utterance) and the text is sent to that pane, the user expects it to be gone from the 依頼 window. It must not be listed, and `proposals.jsonl` must not hold it as `pending` or `review`. This is the rule `DeliveredNotListed` of [../boundary/Boundary.tla](../boundary/Boundary.tla): text already put in a field or a pane is not listed as a request. The user adopted it, and #99 fixed the wake path: `deliverWakeDictation` (`PaneRoute.swift`) writes journal delivery `pane` when the pane took the text and `paste` otherwise, before `DictationHistory.add` sees the row.

**This journey is expected to pass. Never weaken it** (for example by sending the pane text through the `history` path, or by accepting a listed request as "also fine"). Before #99 it failed: the row kept delivery `null`, `eligibleForTriage` was true, and the text was listed; the boundary model's counterexample shows that path. The model (`../boundary/Boundary.tla`, `TextPaneMatch` writes `null` before routing) still follows the pre-#99 order, so it still breaks `DeliveredNotListed`; it has not been updated or rerun since #99. Regression check: `tests/macos/PaneTriage/run.sh`, which `tests/check.sh` runs on every change, drives the real `deliverWakeDictation` with a fake tmux and checks the journal delivery and that the triage callback never fires. It does not open the 依頼 window, read `proposals.jsonl`, or use real Superwhisper, so those stay unverified on the real app. Formal check: the boundary state machine and [verify-triage-execution](../../verify-triage-execution/SKILL.md) (what happens to a request once it is listed).

## Sub-features

- `PT1 pane delivery is not listed.` After a pane took the text, the 依頼 window and `proposals.jsonl` have no `pending` or `review` entry for it, and the journal row has delivery `pane`. Expected to pass. PaneTriage checks the journal value and the triage callback (`journal=pane`, `triage=false`); the real app is not driven (see Gotchas).
- `PT2 field delivery is not listed.` Text Superwhisper pasted into a field when no pane matched has journal delivery `paste` and is not listed (`deliverWakeDictation`, `.paste`). Expected to pass. PaneTriage checks `journal=paste`, `triage=false`; the real app is not driven.
- `PT3 a stuck tmux does not stop the delivery.` A `list-panes` or `send-keys` that does not answer is killed after 5 s with `tmux: <label> timed out after 5 s; nothing sent`, and Superwhisper's paste stays (281bab0, `waitForTmux`). Not driven.

## How to get to it (user POV)

- Have a tmux pane named `vsverify` (window name, `tmux rename-window vsverify`).
- Say `音声入力`, then a sentence that contains `vsverify`, for example 「vsverify にテストを走らせて」, and pause. The text appears in that pane.
- Open 依頼 from the menu bar. The sentence must not be in the list.

## Driving it with verify.sh

Not drivable with `$V` today. What a run would need, and what it must show:

1. Use an isolated tmux server, never the user's. The code runs plain `tmux list-panes -a` and `tmux send-keys -t <id>` (`PaneRoute.swift` `fetchPanes`, `sendKeysToPane`), with the executable resolved from `PATH` (`tmuxExecutable`) and no `-L` or `-S` option, so the only pointer is the environment: `TMUX_TMPDIR=<scratch> tmux new-session -d -s vsverify -n vsverify`, and the same `TMUX_TMPDIR` in the environment of the process under test.
2. Run a dictation whose `dictation` config uses real Superwhisper, with the user's agreement, in a process that has that `TMUX_TMPDIR`. The installed VoiceSwitch.app does not (never drive it).
3. After the pane took the text: `TMUX_TMPDIR=<scratch> tmux capture-pane -p -t vsverify` shows the sentence (the side effect), the log has `tmux: hits=1 ... -> send %<n>`, and the journal row for it has delivery `pane` (the file and field layout are unverified here; read `DictationJournal.swift`).
4. Expected end state: no `pending` or `review` line for that text in `proposals.jsonl`. The row's `delivery` is `pane`, so `eligibleForTriage` is false and the entry is never classified. A listed entry is a regression; quote the `proposals.jsonl` line as the failure.

## Gotchas

- Why `--simulate` cannot reach it. `deliverWakeDictation` has one caller, `MacApp.swift:981`, after a Superwhisper result. The Superwhisper-free path (`transcribeToHistory`, `MacApp.swift` near 2235) never calls `deliverWakeDictation`: it journals `.history` for an automatic or action utterance without running anything, and otherwise pastes first and then journals what reached the user through `deliverThenJournal` (`.paste`, `.sticky` or `.pane`, else `.history`). A missing-mode config returns before `open`, so no result ever arrives.
- Why `--triage-fixture` cannot reach it. Its `dictations` are added with `DictationJournal.note(id, delivery: .history)` (`main.swift:227`), so the fixture cannot express a `null` delivery or a pane. It does show the listing half: `triage.py sure` lists a history row and sends it, which is also what a `null` row would get (`WakeSafety.swift:126`, `eligibleForTriage`; `TriageService.swift:185` has no other filter). That is a function of the filter, not proof that a pane delivery is listed.
- Where the fix is: before #99, `MacApp.swift` wrote `nil` when `dictationMayRouteToPane` was true, before `routeDictation`, and nothing updated it after `PaneTakesIt`. Now `deliverWakeDictation` asks `DictationHistory.admits` first, routes, then writes `pane` or `paste` and adds the row.
- A tmux that never answers: `list-panes` times out after 5 s and logs `tmux: list-panes timed out after 5 s; nothing sent` (281bab0). Every dictation then waits up to 5 s per tmux call before Superwhisper's paste stands, so do not start the run while the user's tmux is wedged.
- `matchingPanes` is a case-insensitive substring match on window name, pane title, command, and discovered agent names, so `vsverify` is a safe label only when no other pane contains it.
