---- MODULE MuseRoute ----
\* One utterance, memo and Muse configured. For a clear request, also try no Muse
\* and no matching route. TriageExec covers manual sends, recovery and retries.
EXTENDS Naturals
CONSTANT Fault
Requests == {"request", "unknownKind", "conflict", "task", "autoTask", "taskRoute", "autoTaskRoute", "localLookup"}
Speech == Requests \cup {"note", "automatic", "screen", "sessionRequest", "assistant",
                         "filler", "unsureIntent", "unsureContent", "failed", "off"}
Calls == {"none", "named", "multiple", "withdrawn"}
Catalogs == {"muse", "other", "missing"}
Targets == {"none", "muse", "named", "other", "dedicated"}
VARIABLES speech, keep, call, catalog, phase, saved, choice, check, timer, sent
vars == <<speech, keep, call, catalog, phase, saved, choice, check, timer, sent>>

Init == /\ speech = "unread" /\ keep = 0 /\ call = "none" /\ catalog = "unknown"
        /\ phase = "said" /\ saved = FALSE /\ choice = "none"
        /\ check = "waiting" /\ timer = "waiting" /\ sent = "none"

\* TriageService.classify checks all nine answers. Without Jev, localDestination
\* can suggest a lookup, never approve one. Tasks and drafts share a rule.
Classify ==
    /\ phase = "said" /\ speech' \in Speech /\ call' \in Calls
    /\ keep' \in (IF speech' \in {"off", "localLookup"} THEN {0} ELSE {6, 7, 8})
    /\ saved' = (call' = "none" /\
         ((speech' \in {"note", "task"} /\ keep' >= 7)
          \/ (speech' \in {"automatic", "screen", "autoTask"} /\ keep' >= 8)
          \/ (Fault = "memo" /\ speech' = "unsureIntent" /\ keep' >= 7)))
    /\ phase' = IF saved' THEN "filed"
                ELSE CASE speech' \in Requests ->
                            IF call' \in {"multiple", "withdrawn"} THEN "review" ELSE "route"
                       [] speech' \in {"failed", "off", "unsureIntent", "unsureContent"} -> "review"
                       [] OTHER -> "filed"
    /\ UNCHANGED <<catalog, choice, check, timer, sent>>

\* TriageService.initialKind / initialRouteIndex. A different route is first
\* in the list. A named call singles it out even when Muse is available.
Select ==
    /\ phase = "route"
    /\ catalog' \in (IF speech = "request" THEN Catalogs ELSE {"muse"})
    /\ choice' = IF catalog' = "missing" THEN "none"
                 ELSE IF call = "named" /\ Fault # "override" THEN "named"
                 ELSE IF (speech = "taskRoute" /\ keep >= 7) \/
                         (speech = "autoTaskRoute" /\ keep >= 8) THEN "dedicated"
                 ELSE IF Fault = "default" THEN "other" ELSE catalog'
    /\ phase' = IF choice' = "none" THEN "review" ELSE "candidate"
    /\ UNCHANGED <<speech, keep, call, saved, check, timer, sent>>

\* TriageService.verify and routeExceptions both gate the timer.
Check ==
    /\ phase = "candidate" /\ check' \in {"passed", "failed", "exception"}
    /\ phase' = IF Fault = "send" \/ (check' = "passed" /\
                    (speech = "request" \/ choice = "dedicated"))
                THEN "pending" ELSE "review"
    /\ UNCHANGED <<speech, keep, call, catalog, saved, choice, timer, sent>>

\* On restore, the old default and an explicit switch can identify the same non-Muse route.
Restore ==
    /\ phase = "pending" /\ choice = "muse" /\ call = "none"
    /\ check' \in {"oldDefault", "switched"} /\ choice' = "other"
    /\ phase' = IF check' = "switched" \/ Fault = "restore" THEN "pending" ELSE "review"
    /\ UNCHANGED <<speech, keep, call, catalog, saved, timer, sent>>

\* TriageService.armTimer / execute invalidate the old deadline on cancellation or target change.
Finish ==
    /\ phase = "pending" /\ timer' \in {"expired", "cancelled", "changed"}
    /\ sent' = IF timer' = "expired" \/ Fault = "timer" THEN choice ELSE "none"
    /\ phase' = "finished"
    /\ UNCHANGED <<speech, keep, call, catalog, saved, choice, check>>

Done == /\ phase \in {"filed", "review", "finished"} /\ UNCHANGED vars
Next == Classify \/ Select \/ Check \/ Restore \/ Finish \/ Done

TypeOK ==
    /\ speech \in Speech \cup {"unread"} /\ keep \in {0, 6, 7, 8} /\ call \in Calls
    /\ catalog \in Catalogs \cup {"unknown"} /\ saved \in BOOLEAN
    /\ phase \in {"said", "filed", "route", "candidate", "review", "pending", "finished"}
    /\ choice \in Targets /\ sent \in Targets
    /\ check \in {"waiting", "passed", "failed", "exception", "oldDefault", "switched"}
    /\ timer \in {"waiting", "expired", "cancelled", "changed"}

ClearMemo ==
    /\ saved <=> (call = "none" /\ speech \in {"note", "automatic", "screen", "task", "autoTask"} /\
                   keep >= (IF speech \in {"automatic", "screen", "autoTask"} THEN 8 ELSE 7))
    /\ saved => (phase = "filed" /\ choice = "none" /\ sent = "none")

RespectCall ==
    /\ call \in {"multiple", "withdrawn"} => (choice = "none" /\ sent = "none")
    /\ (call = "named" /\ catalog \in {"muse", "other"}) => choice = "named"
    /\ choice = "named" => call = "named"
    /\ catalog = "missing" => (choice = "none" /\ phase = "review")

MuseFirst ==
    /\ (speech \in Requests /\ call \in {"none", "named"} /\ ~saved /\ catalog = "unknown")
       => phase = "route"
    /\ (catalog \in {"muse", "other"} /\ call = "none") =>
         IF check \in {"oldDefault", "switched"} THEN choice = "other"
         ELSE IF speech \in {"taskRoute", "autoTaskRoute"} /\ keep >= (IF speech = "taskRoute" THEN 7 ELSE 8)
         THEN choice = "dedicated" ELSE choice = catalog

PermissionRequired ==
    /\ choice # "none" => (speech \in Requests /\ ~saved)
    /\ phase \in {"pending", "finished"} <=>
         (check \in {"passed", "switched"} /\ choice # "none" /\ (speech = "request" \/
           (speech \in {"taskRoute", "autoTaskRoute"} /\ choice = "dedicated" /\ call = "none")))
    /\ sent # "none" => (timer = "expired" /\ sent = choice /\ phase = "finished")
    /\ (phase = "finished" /\ timer = "expired") => sent # "none"
====
