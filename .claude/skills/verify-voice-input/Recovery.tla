----------------------------- MODULE Recovery -----------------------------
\* A normal wake dictation after awaitResult / FindResult. A newer row has a different id.
VARIABLES retained, cleared, newer, phase, copy
vars == <<retained, cleared, newer, phase, copy>>

Init == /\ retained \in BOOLEAN /\ cleared = FALSE /\ newer = FALSE
        /\ phase = "waiting" /\ copy = "none"
Record ==
    /\ phase = "waiting"
    /\ phase' = IF retained /\ ~cleared THEN "offer" ELSE "skip"
    /\ UNCHANGED <<retained, cleared, newer, copy>>
Clear ==
    /\ phase \in {"waiting", "offer"} /\ ~cleared
    /\ cleared' = TRUE /\ newer' = FALSE
    /\ UNCHANGED <<retained, phase, copy>>
Another ==
    /\ phase = "offer" /\ ~newer
    /\ newer' = TRUE
    /\ UNCHANGED <<retained, cleared, phase, copy>>
Select ==
    /\ phase = "offer"
    /\ phase' = "selected"
    /\ copy' = IF cleared THEN "none" ELSE "original"
    /\ UNCHANGED <<retained, cleared, newer>>
Done == phase \in {"skip", "selected"} /\ UNCHANGED vars
Next == Record \/ Clear \/ Another \/ Select \/ Done
Spec == Init /\ [][Next]_vars

\* The retained row is offered, and only selecting that same live id returns the original.
SelectedOriginal ==
    /\ (phase \in {"offer", "selected"} => retained)
    /\ (phase = "skip" => ~retained \/ cleared)
    /\ copy = IF phase = "selected" /\ retained /\ ~cleared THEN "original" ELSE "none"
============================================================================
