---- MODULE NamedRoute ----
EXTENDS Integers

\* One request with a clear kind, two candidates. None means an ambiguous or unavailable call.
\* Without a call the default is the index of Muse, or 0 when absent. Other review rules are represented by flagged.
None == -1
Candidates == {0, 1}
VARIABLES wanted, heavy, phase, saved, row, verified, sent
vars == <<wanted, heavy, phase, saved, row, verified, sent>>

Init == /\ wanted \in Candidates \cup {None}
        /\ heavy \in Candidates \cup {None}
        /\ phase = "said"
        /\ saved = None /\ row = None /\ verified = None /\ sent = None

\* TriageService.classify selects before asking Jev. The reply is input to the reducer.
Selected == wanted
Classify ==
    /\ phase = "said"
    /\ \E agreed, flagged \in BOOLEAN :
        /\ saved' = Selected
        /\ row' = Selected
        /\ verified' = IF Selected = heavy /\ agreed THEN Selected ELSE None
        /\ phase' = IF row' = None \/ flagged \/ (row' = heavy /\ verified' # row')
                    THEN "review" ELSE "pending"
    /\ UNCHANGED <<wanted, heavy, sent>>

\* A manual change replaces the spoken choice. A heavy replacement always needs review.
SwitchDestination ==
    /\ phase = "pending"
    /\ \E i \in Candidates, flagged \in BOOLEAN :
        /\ i # row
        /\ wanted' = i /\ saved' = i /\ row' = i /\ verified' = None
        /\ phase' = IF flagged \/ i = heavy THEN "review" ELSE "pending"
    /\ UNCHANGED <<heavy, sent>>

\* graceExpire and start are synchronous. execute checks the saved index before runAction.
GraceExpire ==
    /\ phase = "pending"
    /\ phase' = IF row = saved THEN "sent" ELSE "stalled"
    /\ sent' = IF row = saved THEN row ELSE None
    /\ UNCHANGED <<wanted, heavy, saved, row, verified>>

Done == /\ phase \in {"review", "sent", "stalled"} /\ UNCHANGED vars
Next == Classify \/ SwitchDestination \/ GraceExpire \/ Done

ConsistentDestination ==
    phase # "said" =>
        /\ saved = wanted /\ row = wanted
        /\ phase # "stalled"
        /\ (phase \in {"pending", "sent"} => wanted # None /\ (wanted = heavy => verified = wanted))
        /\ (phase = "sent" => sent = wanted)
====
