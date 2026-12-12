---------------------------- MODULE Recording ----------------------------
\* First recording has only result. The second folder, if present, may lack readable metadata.
\* Each case gives the recording's mode, requested LLM, current LLM, and second folder.
Cases == { <<"protected", FALSE, FALSE, "none">>,
           <<"automatic", FALSE, FALSE, "none">>,
           <<"automatic", TRUE, FALSE, "none">>,
           <<"", FALSE, FALSE, "none">>,
           <<"protected", TRUE, FALSE, "none">>,
           <<"protected", FALSE, TRUE, "none">>,
           <<"redaction", FALSE, FALSE, "none">>,
           <<"redaction", TRUE, FALSE, "none">>,
           <<"unknown", FALSE, FALSE, "none">>,
           <<"protected", TRUE, FALSE, "changed">>,
           <<"protected", FALSE, FALSE, "missing">>,
           <<"protected", FALSE, FALSE, "partial">>,
           <<"protected", FALSE, FALSE, "ready">> }

VARIABLES sample, stage
vars == <<sample, stage>>
Ambiguous == sample[4] \in {"missing", "partial", "ready"}
Wait == sample[1] \notin {"protected", "automatic"} \/ sample[2] \/ sample[3]
Init == sample \in Cases /\ stage = "interim"
Poll ==
    /\ stage = "interim"
    /\ stage' = IF Ambiguous THEN "withheld"
                ELSE IF Wait THEN "waiting" ELSE "original"
    /\ UNCHANGED sample
Finish ==
    /\ stage = "waiting"
    /\ stage' = IF sample[4] = "changed" THEN "withheld" ELSE "polished"
    /\ UNCHANGED sample
Done == stage \in {"original", "polished", "withheld"} /\ UNCHANGED vars
Next == Poll \/ Finish \/ Done
Spec == Init /\ [][Next]_vars

\* Only a single protected recording with no pending model may expose its initial result.
SafeResult ==
    CASE stage = "original" -> sample \in {<<"protected", FALSE, FALSE, "none">>,
                                             <<"automatic", FALSE, FALSE, "none">>}
      [] stage = "polished" -> sample[4] = "none"
      [] stage = "withheld" -> sample[4] # "none"
      [] OTHER -> TRUE
==========================================================================
