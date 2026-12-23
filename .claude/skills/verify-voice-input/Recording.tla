---------------------------- MODULE Recording ----------------------------
\* First recording has only result. The second folder, if present, may lack readable metadata.
\* Each case gives the recording's mode, requested LLM, current LLM, second folder, the recording's own
\* languageModelKey (TRUE: not empty), and the mode name a paste-mode handoff expects ("any": no paste mode).
Cases == { <<"protected", FALSE, FALSE, "none", FALSE, "any">>,
           <<"automatic", FALSE, FALSE, "none", FALSE, "any">>,
           <<"automatic", TRUE, FALSE, "none", FALSE, "any">>,
           <<"", FALSE, FALSE, "none", FALSE, "any">>,
           <<"protected", TRUE, FALSE, "none", FALSE, "any">>,
           <<"protected", FALSE, TRUE, "none", FALSE, "any">>,
           <<"protected", FALSE, FALSE, "none", TRUE, "any">>,
           <<"redaction", FALSE, FALSE, "none", FALSE, "any">>,
           <<"redaction", TRUE, FALSE, "none", FALSE, "any">>,
           <<"unknown", FALSE, FALSE, "none", FALSE, "any">>,
           <<"protected", TRUE, FALSE, "changed", FALSE, "any">>,
           <<"protected", FALSE, FALSE, "missing", FALSE, "any">>,
           <<"protected", FALSE, FALSE, "partial", FALSE, "any">>,
           <<"protected", FALSE, FALSE, "ready", FALSE, "any">>,
           <<"protected", FALSE, FALSE, "none", FALSE, "protected">>,
           <<"protected", TRUE, FALSE, "none", TRUE, "protected">>,
           <<"automatic", FALSE, FALSE, "none", FALSE, "protected">>,
           <<"redaction", TRUE, FALSE, "none", TRUE, "protected">>,
           <<"", FALSE, FALSE, "none", FALSE, "protected">> }

VARIABLES sample, stage
vars == <<sample, stage>>
Ambiguous == sample[4] \in {"missing", "partial", "ready"}
OtherMode == sample[6] # "any" /\ sample[1] # sample[6]
Wait == sample[1] \notin {"protected", "automatic"} \/ sample[2] \/ sample[3] \/ sample[5]
Init == sample \in Cases /\ stage = "interim"
Poll ==
    /\ stage = "interim"
    /\ stage' = IF Ambiguous \/ OtherMode THEN "withheld"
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
\* With a paste mode, only a recording made in that mode may expose any text.
SafeResult ==
    CASE stage = "original" -> /\ sample[1] \in {"protected", "automatic"} /\ sample[4] = "none"
                               /\ ~sample[2] /\ ~sample[3] /\ ~sample[5] /\ sample[6] \in {"any", sample[1]}
      [] stage = "polished" -> sample[4] = "none" /\ sample[6] \in {"any", sample[1]}
      [] stage = "withheld" -> sample[4] # "none" \/ sample[6] \notin {"any", sample[1]}
      [] OTHER -> TRUE
==========================================================================
