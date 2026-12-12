----------------------------- MODULE Recovery -----------------------------
\* A normal wake dictation after awaitResult / FindResult. A newer row has a different id.
\* Protected mode, rewrite outcome, whether an original must be offered.
Cases == { <<TRUE, "changed", TRUE>>, <<TRUE, "empty-final", TRUE>>,
           <<TRUE, "polished", FALSE>>, <<TRUE, "plain", FALSE>>,
           <<FALSE, "changed", FALSE>>, <<FALSE, "empty-final", FALSE>> }
VARIABLES sample, cleared, newer, phase, copy
vars == <<sample, cleared, newer, phase, copy>>
retained == sample[3]
Offer == sample[1] /\ sample[2] \in {"changed", "empty-final"}

Init == /\ sample \in Cases /\ cleared = FALSE /\ newer = FALSE
        /\ phase = "waiting" /\ copy = "none"
Record ==
    /\ phase = "waiting"
    /\ phase' = IF Offer /\ ~cleared THEN "offer" ELSE "skip"
    /\ UNCHANGED <<sample, cleared, newer, copy>>
Clear ==
    /\ phase \in {"waiting", "offer"} /\ ~cleared
    /\ cleared' = TRUE /\ newer' = FALSE
    /\ UNCHANGED <<sample, phase, copy>>
Another ==
    /\ phase = "offer" /\ ~newer
    /\ newer' = TRUE
    /\ UNCHANGED <<sample, cleared, phase, copy>>
Select ==
    /\ phase = "offer"
    /\ phase' = "selected"
    /\ copy' = IF cleared THEN "none" ELSE "original"
    /\ UNCHANGED <<sample, cleared, newer>>
Done == phase \in {"skip", "selected"} /\ UNCHANGED vars
Next == Record \/ Clear \/ Another \/ Select \/ Done
Spec == Init /\ [][Next]_vars

\* The retained row is offered, and only selecting that same live id returns the original.
SelectedOriginal ==
    /\ (phase \in {"offer", "selected"} => retained)
    /\ (phase = "skip" => ~retained \/ cleared)
    /\ copy = IF phase = "selected" /\ retained /\ ~cleared THEN "original" ELSE "none"
============================================================================
