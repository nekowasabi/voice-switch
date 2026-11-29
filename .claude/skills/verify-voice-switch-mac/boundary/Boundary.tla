---- MODULE Boundary ----
\* One Mac utterance crossing the boundaries: config -> Superwhisper -> journal -> tmux pane -> triage -> send.
\* Facts: MacApp.swift:950-978 (journal delivery is written before routeDictation and never updated),
\* PaneRoute.swift:596 (null when a pane may match), WakeSafety.swift:126,160 (null or history goes to triage),
\* TriageService.swift:185 (no other filter), docs/journal-triage-execution.md (pending/review/executing/unknown).
EXTENDS Naturals

VARIABLES cfgFile, running, utt, journal, landed, req, sent, retried
vars == <<cfgFile, running, utt, journal, landed, req, sent, retried>>

TypeOK ==
  /\ cfgFile \in {"good", "broken"} /\ running \in {"good", "broken"}
  /\ utt \in {"talking", "noText", "routing", "done"}
  /\ journal \in {"none", "paste", "null", "history"}
  /\ landed \in {"none", "field", "pane", "historyOnly"}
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
TextPaneMatch == utt = "talking" /\ utt' = "routing" /\ journal' = "null"
              /\ UNCHANGED <<cfgFile, running, landed, ReqVars>>
TextControlled == utt = "talking" /\ utt' = "done" /\ journal' = "history" /\ landed' = "historyOnly"
              /\ UNCHANGED <<cfgFile, running, ReqVars>>

\* --- tmux boundary (5 s timeout or failure: Superwhisper's auto-paste already put it in the field)
PaneTakesIt == utt = "routing" /\ utt' = "done" /\ landed' = "pane" /\ UNCHANGED <<cfgFile, running, journal, ReqVars>>
PaneFails == utt = "routing" /\ utt' = "done" /\ landed' = "field" /\ UNCHANGED <<cfgFile, running, journal, ReqVars>>

\* --- triage boundary (runs on rows whose journal delivery is null or history)
Listed == journal \in {"null", "history"} /\ req = "none"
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

Done == utt \in {"noText", "done"} /\ (journal \in {"none", "paste"} \/ req \in {"ran", "dismissed", "notRequest"})
        /\ UNCHANGED vars

Next == YouBreakConfig \/ YouFixConfig \/ NoText \/ TextNoPane \/ TextPaneMatch
     \/ TextControlled \/ PaneTakesIt \/ PaneFails \/ JevSure \/ JevUnsure \/ JevNotRequest \/ GraceEnds
     \/ YouCancel \/ YouSend \/ SendOk \/ SendFails \/ CrashBefore \/ CrashAfter \/ YouRetry \/ Done

Spec == Init /\ [][Next]_vars

\* Rules
\* The app always runs on a config that parsed, even while the file on disk is broken.
RunsOnGoodConfig == running = "good"
\* A request goes out more than once only when you chose to retry it (AtMostOnce).
AtMostOnce == sent <= 1 \/ retried
\* (proposed, from journal-triage-design.md:50) Text already put in a field or a pane is not listed as a request.
DeliveredNotListed == landed \in {"field", "pane"} => req \in {"none", "notRequest"}
====
