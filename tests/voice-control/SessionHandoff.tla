---- MODULE SessionHandoff ----
EXTENDS Naturals
CONSTANT Fault

\* One recording ID while retained in DictationHistory, plus one overlapping
\* or repeated callback. "old" denotes a different recording or generation.
VARIABLES phase, route, proof, invalidated, row, starts, replayed, posted, listed
vars == <<phase, route, proof, invalidated, row, starts, replayed, posted, listed>>
Routes == {"target", "paste", "automatic"}
Phases == {"checking", "ready", "claimed", "written", "stored", "discarded", "done"}

Init ==
    /\ phase = "checking" /\ route \in Routes /\ proof = "none" /\ invalidated = FALSE
    /\ row = "empty" /\ starts = 0 /\ replayed = FALSE /\ posted = FALSE /\ listed = FALSE

\* Last recognition or speaker verdict for the live session. A late one must
\* not authorize this session, even when its text was identical.
Complete ==
    /\ phase = "checking"
    /\ proof' \in {"current", "old", "failed"}
    /\ phase' = IF proof' = "current" \/ (proof' = "old" /\ Fault = "stale")
                THEN "ready" ELSE IF proof' = "old" THEN "checking" ELSE "discarded"
    /\ UNCHANGED <<route, invalidated, row, starts, replayed, posted, listed>>

\* Generation invalidation before the claim, or loss of focus before a key.
Invalidate ==
    /\ phase \in {"checking", "ready", "written"} /\ ~invalidated
    /\ invalidated' = TRUE
    /\ UNCHANGED <<phase, route, proof, row, starts, replayed, posted, listed>>

\* VoiceTarget reserves an action row first. A paste reserves the ID but
\* records its outcome only after the attempt. Automatic journal-only
\* recordings do not enter a configured target.
Claim ==
    /\ phase = "ready"
    /\ phase' = IF invalidated THEN "discarded" ELSE IF route = "automatic" THEN "stored" ELSE "claimed"
    /\ row' = IF invalidated THEN "empty" ELSE CASE route = "target" -> "action"
                [] route = "automatic" -> "history" [] OTHER -> "reserved"
    /\ starts' = IF phase' = "claimed" THEN 1 ELSE 0
    /\ UNCHANGED <<route, proof, invalidated, replayed, posted, listed>>

Attempt ==
    /\ phase = "claimed"
    /\ \E ok \in BOOLEAN :
        /\ phase' = IF ok /\ route = "target" THEN "written" ELSE "stored"
        /\ row' = IF route = "target" THEN
                      IF ~ok /\ Fault = "fallback" THEN "history" ELSE "action"
                  ELSE IF ok THEN "paste" ELSE "history"
    /\ UNCHANGED <<route, proof, invalidated, starts, replayed, posted, listed>>

\* Key posting is the irreversible boundary. An ambiguous outcome is not retried.
Finish ==
    /\ phase = "written" /\ phase' = "stored"
    /\ posted' \in (IF invalidated /\ Fault # "focus" THEN {FALSE} ELSE BOOLEAN)
    /\ UNCHANGED <<route, proof, invalidated, row, starts, replayed, listed>>

Duplicate ==
    /\ phase \in {"claimed", "written", "stored", "done"} /\ ~replayed
    /\ replayed' = TRUE
    /\ starts' = IF (Fault = "inflight" /\ row = "reserved") \/
                     (Fault = "repeat" /\ row \in {"action", "paste"}) THEN starts + 1 ELSE starts
    /\ UNCHANGED <<phase, route, proof, invalidated, row, posted, listed>>

List ==
    /\ phase = "stored" /\ phase' = "done"
    /\ listed' = (row = "history")
    /\ UNCHANGED <<route, proof, invalidated, row, starts, replayed, posted>>

Done == phase \in {"done", "discarded"} /\ UNCHANGED vars
Next == Complete \/ Invalidate \/ Claim \/ Attempt \/ Finish \/ Duplicate \/ List \/ Done
TypeOK ==
    /\ phase \in Phases /\ route \in Routes /\ starts \in 0..2
    /\ row \in {"empty", "reserved", "action", "paste", "history"}
    /\ proof \in {"none", "current", "old", "failed"}
    /\ invalidated \in BOOLEAN /\ replayed \in BOOLEAN /\ posted \in BOOLEAN /\ listed \in BOOLEAN
CurrentResult == starts > 0 \/ row # "empty" => proof = "current"
OneClaim == starts <= 1
NoRedirect == listed => route # "target" /\ ~posted
NoStaleSend == posted => route = "target" /\ ~invalidated
HistoryOnly == phase = "done" => (listed = (row = "history"))
====
