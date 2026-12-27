--------------------------- MODULE SendStarts ---------------------------
EXTENDS Naturals, Sequences

\* One proposal, up to one retry. The main actor handles one accepted
\* event through its synchronous start effect before the next event.
VARIABLES stage, expected, observed
vars == <<stage, expected, observed>>
Init == /\ stage \in {"pending", "review"} /\ expected = <<>> /\ observed = <<>>

\* TriageService.apply writes one row. _proposals counts only executing.
Persist(next, trigger) ==
    /\ stage' = next
    /\ observed' = IF next = "executing" THEN Append(observed, trigger) ELSE observed

Start(event) == Persist("executing", IF event = "graceExpire" THEN "timer" ELSE "manual")
Expire == /\ stage = "pending" /\ Start("graceExpire")
          /\ expected' = Append(expected, "timer")
Send == /\ stage \in {"pending", "review"} /\ Start("sendNow")
        /\ expected' = Append(expected, "manual")
Retry == /\ stage \in {"unknown", "failed"} /\ Len(expected) < 2 /\ Start("retry")
         /\ expected' = Append(expected, "manual")

Switch == /\ stage = "pending" /\ Persist("pending", "none") /\ UNCHANGED expected
Fail == /\ stage = "executing" /\ Persist("failed", "none") /\ UNCHANGED expected
Restart == /\ stage = "executing" /\ stage' = "unknown" /\ UNCHANGED <<expected, observed>>
Finish == /\ stage \in {"executing", "unknown", "failed"} /\ Persist("done", "none") /\ UNCHANGED expected
Dismiss == /\ stage \in {"pending", "review", "failed", "unknown"}
           /\ Persist("dismissed", "none") /\ UNCHANGED expected
Done == /\ stage \in {"done", "dismissed"} /\ UNCHANGED vars

Next == Expire \/ Send \/ Retry \/ Switch \/ Fail \/ Restart \/ Finish \/ Dismiss \/ Done
Spec == Init /\ [][Next]_vars
EachStartOnce == observed = expected
=========================================================================
