---- MODULE Boundary ----
\* One Mac utterance crossing the boundaries: config -> Superwhisper -> journal -> tmux pane -> triage -> send.
\* Facts: handoff in MacApp.swift; deliverWakeDictation and deliverThenJournal in PaneRoute.swift (the attempt runs, then
\* the journal records what it reached, then DictationHistory.add); DictationHistory.reopenForTriage and eligibleForTriage in
\* WakeSafety.swift (history goes to triage), docs/journal-triage-execution.md (pending/review/executing/unknown).
EXTENDS Naturals

VARIABLES cfgFile, running, utt, journal, landed, req, sent, retried
vars == <<cfgFile, running, utt, journal, landed, req, sent, retried>>

TypeOK ==
  /\ cfgFile \in {"good", "broken"} /\ running \in {"good", "broken"}
  /\ utt \in {"talking", "noText", "routing", "sticky", "acting", "done"}
  /\ journal \in {"none", "paste", "pane", "sticky", "action", "history"}
  /\ landed \in {"none", "field", "pane", "action", "historyOnly"}
  /\ req \in {"none", "pending", "review", "notRequest", "executing", "ran", "failed", "unknown", "dismissed"}
  /\ sent \in 0..2 /\ retried \in BOOLEAN

Init == /\ cfgFile = "good" /\ running = "good" /\ utt = "talking" /\ journal = "none"
        /\ landed = "none" /\ req = "none" /\ sent = 0 /\ retried = FALSE

UttVars == <<journal, landed, utt>>
ReqVars == <<req, sent, retried>>

\* --- config boundary (Config.swift reloadIfChanged keeps the previous settings on failure)
YouBreakConfig == cfgFile = "good" /\ cfgFile' = "broken" /\ UNCHANGED <<running, UttVars, ReqVars>>
YouFixConfig == cfgFile = "broken" /\ cfgFile' = "good" /\ UNCHANGED <<running, UttVars, ReqVars>>
\* A reload while the file is broken keeps the previous settings, so running never changes (no step).

\* --- Superwhisper boundary (30 s wait or empty text gives noResult: no journal row)
NoText == utt = "talking" /\ utt' = "noText" /\ UNCHANGED <<cfgFile, running, journal, landed, ReqVars>>
TextNoPane == utt = "talking" /\ utt' = "done" /\ journal' = "paste" /\ landed' = "field"
              /\ UNCHANGED <<cfgFile, running, ReqVars>>
TextPaneMatch == utt = "talking" /\ utt' = "routing" /\ UNCHANGED <<cfgFile, running, journal, landed, ReqVars>>
TextSticky == utt = "talking" /\ utt' = "sticky" /\ UNCHANGED <<cfgFile, running, journal, landed, ReqVars>>
\* The action row is journaled before the action runs.
TextAction == utt = "talking" /\ utt' = "acting" /\ journal' = "action" /\ UNCHANGED <<cfgFile, running, landed, ReqVars>>
TextControlled == utt = "talking" /\ utt' = "done" /\ journal' = "history" /\ landed' = "historyOnly"
              /\ UNCHANGED <<cfgFile, running, ReqVars>>

\* --- tmux boundary (5 s timeout or failure: Superwhisper's auto-paste already put it in the field)
PaneTakesIt == utt = "routing" /\ utt' = "done" /\ landed' = "pane" /\ journal' = "pane" /\ UNCHANGED <<cfgFile, running, ReqVars>>
PaneFails == utt = "routing" /\ utt' = "done" /\ landed' = "field" /\ journal' = "paste" /\ UNCHANGED <<cfgFile, running, ReqVars>>

\* --- sticky and wake-action boundary (only a failure before anything left the Mac reaches triage)
StickyLands == utt = "sticky" /\ utt' = "done" /\ landed' = "field" /\ journal' = "sticky" /\ UNCHANGED <<cfgFile, running, ReqVars>>
StickyFails == utt = "sticky" /\ utt' = "done" /\ landed' = "historyOnly" /\ journal' = "history" /\ UNCHANGED <<cfgFile, running, ReqVars>>
ActionRuns == utt = "acting" /\ utt' = "done" /\ landed' = "action" /\ UNCHANGED <<cfgFile, running, journal, ReqVars>>
ActionNotSent == utt = "acting" /\ utt' = "done" /\ landed' = "historyOnly" /\ journal' = "history" /\ UNCHANGED <<cfgFile, running, ReqVars>>

\* --- triage boundary (runs on rows whose journal delivery is history)
Listed == journal = "history" /\ req = "none"
JevSure == Listed /\ req' = "pending" /\ UNCHANGED <<cfgFile, running, UttVars, sent, retried>>
JevUnsure == Listed /\ req' = "review" /\ UNCHANGED <<cfgFile, running, UttVars, sent, retried>>
JevNotRequest == Listed /\ req' = "notRequest" /\ UNCHANGED <<cfgFile, running, UttVars, sent, retried>>
GraceEnds == req = "pending" /\ req' = "executing" /\ UNCHANGED <<cfgFile, running, UttVars, sent, retried>>
YouCancel == req \in {"pending", "review", "failed", "unknown"} /\ req' = "dismissed"
             /\ UNCHANGED <<cfgFile, running, UttVars, sent, retried>>
YouSend == req = "review" /\ req' = "executing" /\ UNCHANGED <<cfgFile, running, UttVars, sent, retried>>
SendOk == req = "executing" /\ req' = "ran" /\ sent' = sent + 1 /\ UNCHANGED <<cfgFile, running, UttVars, retried>>
SendFails == req = "executing" /\ req' = "failed" /\ UNCHANGED <<cfgFile, running, UttVars, sent, retried>>
CrashBefore == req = "executing" /\ req' = "unknown" /\ UNCHANGED <<cfgFile, running, UttVars, sent, retried>>
CrashAfter == req = "executing" /\ req' = "unknown" /\ sent' = sent + 1 /\ UNCHANGED <<cfgFile, running, UttVars, retried>>
YouRetry == req \in {"failed", "unknown"} /\ ~retried /\ req' = "executing" /\ retried' = TRUE
            /\ UNCHANGED <<cfgFile, running, UttVars, sent>>

Done == utt \in {"noText", "done"} /\ (journal # "history" \/ req \in {"ran", "dismissed", "notRequest"})
        /\ UNCHANGED vars

Next == YouBreakConfig \/ YouFixConfig \/ NoText \/ TextNoPane \/ TextPaneMatch
     \/ TextSticky \/ StickyLands \/ StickyFails \/ TextAction \/ ActionRuns \/ ActionNotSent
     \/ TextControlled \/ PaneTakesIt \/ PaneFails \/ JevSure \/ JevUnsure \/ JevNotRequest \/ GraceEnds
     \/ YouCancel \/ YouSend \/ SendOk \/ SendFails \/ CrashBefore \/ CrashAfter \/ YouRetry \/ Done

Spec == Init /\ [][Next]_vars

\* Rules
\* The app always runs on a config that parsed, even while the file on disk is broken.
RunsOnGoodConfig == running = "good"
\* A request goes out more than once only when you chose to retry it (AtMostOnce).
AtMostOnce == sent <= 1 \/ retried
\* Text already put in a field or a pane, or handed to an action that ran, is not listed as a request.
DeliveredNotListed == landed \in {"field", "pane", "action"} => req \in {"none", "notRequest"}
====
