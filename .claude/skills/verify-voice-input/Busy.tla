------------------------------- MODULE Busy -------------------------------
\* A second recording reaches submit while the first handoff is running.
\* The notice is independent of the first result's HUD. Expiry is controlled by the UI.
VARIABLES ordinary, stage, firstDone, shown
vars == <<ordinary, stage, firstDone, shown>>
Init == ordinary \in BOOLEAN /\ stage = "ready" /\ firstDone = FALSE /\ shown = FALSE
Reject ==
    /\ stage = "ready" /\ ~firstDone
    /\ stage' = "rejected"
    /\ UNCHANGED <<ordinary, firstDone, shown>>
Show ==
    /\ stage = "rejected" /\ ordinary
    /\ stage' = "posted" /\ shown' = TRUE
    /\ UNCHANGED <<ordinary, firstDone>>
Complete ==
    /\ ~firstDone
    /\ firstDone' = TRUE
    /\ UNCHANGED <<ordinary, stage, shown>>
Expire ==
    /\ stage = "posted"
    /\ stage' = "expired" /\ shown' = FALSE
    /\ UNCHANGED <<ordinary, firstDone>>
Done == firstDone /\ (stage \in {"ready", "expired"} \/ ~ordinary) /\ UNCHANGED vars
Next == Reject \/ Show \/ Complete \/ Expire \/ Done
Spec == Init /\ [][Next]_vars

OnlyDroppedInput == (shown = (stage = "posted")) /\ (shown => ordinary)
============================================================================
