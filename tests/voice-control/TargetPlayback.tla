---- MODULE TargetPlayback ----
CONSTANT Fault
\* Address and body share the same recording. "lost" records the input, not the implementation's decision.
VARIABLES phase, played, lost, source, speaker
Allowed == {"enrollmentOff", "verified"}
Open == phase \in {"address", "body"}
Init ==
    /\ phase \in {"address", "body"} /\ source = "clear"
    /\ played = FALSE /\ lost = FALSE /\ speaker = "pending"
Render ==
    /\ Open /\ played' = TRUE
    /\ source' = IF source = "unverified" /\ Fault # "restore" THEN source ELSE "playing"
    /\ UNCHANGED <<phase, lost, speaker>>
Silence ==
    /\ Open
    /\ source' = IF Fault = "forget" THEN "clear" ELSE source
    /\ UNCHANGED <<phase, played, lost, speaker>>
Gap ==
    /\ Open
    /\ \E event \in {"onset", "continuing"} :
        /\ lost' = (lost \/ played)
        /\ source' = IF source = "playing" /\ ~(Fault = "continue" /\ event = "continuing")
                     THEN "unverified" ELSE source
    /\ UNCHANGED <<phase, played, speaker>>
Addressed ==
    /\ phase = "address" /\ phase' = "body"
    /\ source' = IF Fault = "address" THEN "clear" ELSE source
    /\ UNCHANGED <<played, lost, speaker>>
Finish ==
    /\ phase = "body"
    /\ speaker' \in Allowed \cup {"belowThreshold", "missing"}
    /\ phase' = IF (source # "unverified" \/ Fault = "trustText")
                /\ (speaker' \in Allowed \/ (Fault = "short" /\ speaker' = "belowThreshold"))
                THEN "eligible" ELSE "held"
    /\ UNCHANGED <<source, lost, played>>
Rearm ==
    /\ phase' \in {"address", "body"} /\ source' = "clear"
    /\ played' = FALSE /\ lost' = FALSE /\ speaker' = "pending"
Next == Render \/ Silence \/ Gap \/ Addressed \/ Finish \/ Rearm
NoUnverifiedAudio == phase = "eligible" => ~lost
RespectThreshold == phase = "eligible" => speaker \in Allowed
NoFalseHold == phase = "held" => lost \/ speaker \notin Allowed
====
