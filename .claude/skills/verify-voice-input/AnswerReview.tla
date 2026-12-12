---------------------------- MODULE AnswerReview ----------------------------
EXTENDS Integers

\* One clear light request, or a thought eligible for a memo. The other seven
\* answers are valid. The last two columns are needs_local and keep_note in %.
Samples == {<<"reply",5,5>>, <<"reply",-1,5>>, <<"memo",5,100>>, <<"memo",5,101>>,
            <<"cache",-1,5>>, <<"cache",5,101>>, <<"stored",-1,5>>, <<"stored",5,101>>,
            <<"changed",5,5>>}
VARIABLES sample, stage, saved
vars == <<sample, stage, saved>>
Origin == sample[1]
Init == /\ sample \in Samples /\ stage = "input"
        /\ saved = IF Origin \in {"stored","changed"} THEN "pending" ELSE "none"

\* TriageClassifier.complete, used by probabilities, TriageFiles.cached and start.
Accepted == \A i \in {2,3}: 0 <= sample[i] /\ sample[i] <= 100
Read ==
    /\ stage = "input" /\ Origin # "changed"
    /\ stage' = IF ~Accepted THEN IF Origin = "cache" THEN "refresh" ELSE "review"
                ELSE IF Origin = "memo" THEN "memo" ELSE "pending"
    /\ UNCHANGED <<sample, saved>>
\* The replacement reply in the service test says it was addressed to the session.
Refresh == /\ stage = "refresh" /\ stage' = "listed" /\ UNCHANGED <<sample, saved>>

\* TriageService.start sees that the saved route was replaced during shutdown.
Changed ==
    /\ stage = "input" /\ Origin = "changed"
    /\ stage' = "held" /\ saved' = "review"
    /\ UNCHANGED sample
Restart ==
    /\ stage = "held" /\ stage' = saved
    /\ UNCHANGED <<sample, saved>>
Expire == /\ stage = "pending" /\ stage' = "auto" /\ UNCHANGED <<sample, saved>>
Confirm ==
    /\ stage \in {"held","review"} /\ stage' = "manual"
    /\ UNCHANGED <<sample, saved>>
Done == stage \in {"auto","manual","memo","listed"} /\ UNCHANGED vars
Next == Read \/ Refresh \/ Changed \/ Restart \/ Expire \/ Confirm \/ Done
Spec == Init /\ [][Next]_vars
OnlyTrustedAutomatic ==
    stage \in {"auto","memo"} => Origin # "changed" /\ sample[2] \in 0..100 /\ sample[3] \in 0..100
=============================================================================
