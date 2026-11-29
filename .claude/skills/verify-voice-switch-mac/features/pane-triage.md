# Text put in a tmux pane is not listed as a triage request

When a wake-word dictation names a tmux pane (its window, title, command, or agent name appears in the utterance) and the text is sent to that pane, the user expects it to be gone from the 依頼 window. It must not be listed, and `proposals.jsonl` must not hold it as `pending` or `review`. This is the proposed rule `DeliveredNotListed` of [../boundary/Boundary.tla](../boundary/Boundary.tla): text already put in a field or a pane is not listed as a request. The user has not decided whether today's behavior is intended.

**This journey is EXPECTED TO FAIL today. Never weaken it** (for example by sending the pane text through the `history` path, or by accepting a listed request as "also fine"). Formal check: the boundary state machine (the proposed rule, which breaks) and [verify-triage-execution](../../verify-triage-execution/SKILL.md) (what happens to a request once it is listed).

## Sub-features

- `PT1 pane delivery is not listed.` After a pane took the text, the 依頼 window and `proposals.jsonl` have no `pending` or `review` entry for it. EXPECTED TO FAIL today. Not driven (see Gotchas).
- `PT2 field delivery is not listed.` Text Superwhisper pasted into a field when no pane matched has journal delivery `paste` and is not listed. Holds today (`MacApp.swift:961`, `.paste`); the same boundary rule covers it. Not driven.
- `PT3 a stuck tmux does not stop the delivery.` A `list-panes` or `send-keys` that does not answer is killed after 5 s with `tmux: <label> timed out after 5 s; nothing sent`, and Superwhisper's paste stays (281bab0, `waitForTmux`). Not driven.

## How to get to it (user POV)

- Have a tmux pane named `vsverify` (window name, `tmux rename-window vsverify`).
- Say `音声入力`, then a sentence that contains `vsverify`, for example 「vsverify にテストを走らせて」, and pause. The text appears in that pane.
- Open 依頼 from the menu bar. The sentence must not be in the list.

## Driving it with verify.sh

Not drivable with `$V` today. What a run would need, and what it must show:

1. Use an isolated tmux server, never the user's. The code runs plain `tmux list-panes -a` and `tmux send-keys -t <id>` (`PaneRoute.swift` `fetchPanes`, `sendKeysToPane`), with the executable resolved from `PATH` (`tmuxExecutable`) and no `-L` or `-S` option, so the only pointer is the environment: `TMUX_TMPDIR=<scratch> tmux new-session -d -s vsverify -n vsverify`, and the same `TMUX_TMPDIR` in the environment of the process under test.
2. Run a dictation whose `dictation` config uses real Superwhisper, with the user's agreement, in a process that has that `TMUX_TMPDIR`. The installed VoiceSwitch.app does not (never drive it).
3. After the pane took the text: `TMUX_TMPDIR=<scratch> tmux capture-pane -p -t vsverify` shows the sentence (the side effect), the log has `tmux: hits=1 ... -> send %<n>`, and the journal row for it has delivery `null` (the file and field layout are unverified here; read `DictationJournal.swift`).
4. Expected end state (proposed rule): no `pending` or `review` line for that text in `proposals.jsonl`. Today the row's `delivery` stays `null`, `eligibleForTriage` is true, and the entry is classified and listed, so the check fails. Quote the `proposals.jsonl` line as the failure.

## Gotchas

- Why `--simulate` cannot reach it. `routeDictation` has one caller, `MacApp.swift:973`, after a Superwhisper result. The Superwhisper-free path (`transcribeToHistory`, `MacApp.swift` near 2235) writes `.history` or `.paste` and never calls `routeDictation`. A missing-mode config returns before `open`, so no result ever arrives.
- Why `--triage-fixture` cannot reach it. Its `dictations` are added with `DictationJournal.note(id, delivery: .history)` (`main.swift:227`), so the fixture cannot express a `null` delivery or a pane. It does show the listing half: `triage.py sure` lists a history row and sends it, which is also what a `null` row would get (`WakeSafety.swift:126`, `eligibleForTriage`; `TriageService.swift:185` has no other filter). That is a function of the filter, not proof that a pane delivery is listed.
- Where the bug is: `MacApp.swift:961` writes `nil` when `dictationMayRouteToPane` is true, before `routeDictation`, and nothing updates it after `PaneTakesIt`. Whether and how to record the delivery after the send is the user's call.
- A tmux that never answers: `list-panes` times out after 5 s and logs `tmux: list-panes timed out after 5 s; nothing sent` (281bab0). Every dictation then waits up to 5 s per tmux call before Superwhisper's paste stands, so do not start the run while the user's tmux is wedged.
- `matchingPanes` is a case-insensitive substring match on window name, pane title, command, and discovered agent names, so `vsverify` is a safe label only when no other pane contains it.
