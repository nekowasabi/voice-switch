---- MODULE TargetPreparation ----
EXTENDS Naturals
CONSTANT Fault
\* An address and body are read in parallel during silence. Either may change before the real cut.
VARIABLES phase, enrolled, prepared, final, used, quiet
vars == <<phase, enrolled, prepared, final, used, quiet>>
\* Nine 30 ms frames are the first observation beyond 250 ms.
Safe == 9
Original == <<"audio", "locale">>
Changes == {<<"longer", "locale">>, <<"shorter", "locale">>,
            <<"replacement", "locale">>, <<"audio", "changed">>}
Init == /\ phase = "recording" /\ enrolled \in BOOLEAN /\ quiet = Safe
        /\ prepared = FALSE /\ final = Original /\ used = <<>>
Pause ==
    /\ phase = "recording"
    /\ phase' \in {"waiting", "stop"} /\ prepared' = (~enrolled \/ Fault = "speaker")
    /\ quiet' = IF phase' = "stop" THEN 0 ELSE Safe
    /\ UNCHANGED <<enrolled, final, used>>
Silence ==
    /\ phase = "stop" /\ quiet < Safe /\ quiet' = quiet + 1
    /\ UNCHANGED <<phase, enrolled, prepared, final, used>>
Resume ==
    /\ phase \in {"waiting", "stop"}
    /\ phase' = "recording" /\ prepared' = FALSE /\ quiet' = Safe
    /\ UNCHANGED <<enrolled, final, used>>
Cut ==
    /\ phase \in {"recording", "waiting", "stop"}
    /\ quiet >= Safe \/ (Fault = "rush" /\ quiet >= 4)
    /\ phase' = "verify" /\ final' \in Changes \cup {Original}
    /\ UNCHANGED <<enrolled, prepared, used, quiet>>
Cancel ==
    /\ phase \in {"recording", "waiting", "stop", "verify"}
    /\ phase' = "cancelled" /\ used' = IF Fault = "cancel" /\ prepared THEN Original ELSE <<>>
    /\ UNCHANGED <<enrolled, prepared, final, quiet>>
Exact == /\ (final[1] = Original[1] \/ (Fault = "prefix" /\ final[1] = "longer"))
         /\ (final[2] = Original[2] \/ Fault = "locale")
Verify ==
    /\ phase = "verify"
    /\ phase' = "checked" /\ used' = IF prepared /\ Exact THEN Original ELSE final
    /\ UNCHANGED <<enrolled, prepared, final, quiet>>
Rearm ==
    /\ phase \in {"checked", "cancelled"}
    /\ phase' = "recording" /\ prepared' = FALSE /\ final' = Original /\ used' = <<>>
    /\ quiet' = Safe /\ UNCHANGED enrolled
Next == Pause \/ Silence \/ Resume \/ Cut \/ Cancel \/ Verify \/ Rearm
CorrectionWindow == phase = "verify" => quiet >= Safe
VerifyFirst == enrolled => ~prepared
OnlyFinal == phase = "checked" => used = final
NoEarlyReadout == phase # "checked" => used = <<>>
====
