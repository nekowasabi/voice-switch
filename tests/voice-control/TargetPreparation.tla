---- MODULE TargetPreparation ----
EXTENDS Naturals
CONSTANT Fault
\* An address and body are read in parallel during silence. Either may change before the real cut.
VARIABLES phase, enrolled, prepared, final, used
vars == <<phase, enrolled, prepared, final, used>>
Original == <<"audio", "locale">>
Changes == {<<"longer", "locale">>, <<"shorter", "locale">>,
            <<"replacement", "locale">>, <<"audio", "changed">>}
Init == /\ phase = "recording" /\ enrolled \in BOOLEAN
        /\ prepared = FALSE /\ final = Original /\ used = <<>>
Pause ==
    /\ phase = "recording"
    /\ phase' = "waiting" /\ prepared' = (~enrolled \/ Fault = "speaker")
    /\ UNCHANGED <<enrolled, final, used>>
Resume ==
    /\ phase = "waiting"
    /\ phase' = "recording" /\ prepared' = FALSE
    /\ UNCHANGED <<enrolled, final, used>>
Cut ==
    /\ phase \in {"recording", "waiting"}
    /\ phase' = "verify" /\ final' \in Changes \cup {Original}
    /\ UNCHANGED <<enrolled, prepared, used>>
Cancel ==
    /\ phase \in {"recording", "waiting", "verify"}
    /\ phase' = "cancelled" /\ used' = IF Fault = "cancel" /\ prepared THEN Original ELSE <<>>
    /\ UNCHANGED <<enrolled, prepared, final>>
Exact == /\ (final[1] = Original[1] \/ (Fault = "prefix" /\ final[1] = "longer"))
         /\ (final[2] = Original[2] \/ Fault = "locale")
Verify ==
    /\ phase = "verify"
    /\ phase' = "checked" /\ used' = IF prepared /\ Exact THEN Original ELSE final
    /\ UNCHANGED <<enrolled, prepared, final>>
Rearm ==
    /\ phase \in {"checked", "cancelled"}
    /\ phase' = "recording" /\ prepared' = FALSE /\ final' = Original /\ used' = <<>>
    /\ UNCHANGED enrolled
Next == Pause \/ Resume \/ Cut \/ Cancel \/ Verify \/ Rearm
VerifyFirst == enrolled => ~prepared
OnlyFinal == phase = "checked" => used = final
NoEarlyReadout == phase # "checked" => used = <<>>
====
