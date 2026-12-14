---- MODULE PlaybackCheck ----
\* Automatic recording after a positive start. Speaker checks are separate in AudioGate.
CONSTANT Fault
VARIABLES phase, played, required, words, voice
Results == {"pass", "miss", "error"}
Init ==
    /\ phase = "live" /\ played = FALSE /\ required = FALSE
    /\ words = "pending" /\ voice = "pending"
Frame ==
    /\ phase = "live"
    /\ \E active \in BOOLEAN :
        /\ played' = (played \/ active)
        /\ required' = (active \/ (required /\ Fault # "forget"))
    /\ UNCHANGED <<phase, words, voice>>
Probe ==
    /\ phase = "live" /\ words \in {"pending", "miss"}
    /\ words' \in Results
    /\ UNCHANGED <<phase, played, required, voice>>
Accept(result) == result = "pass" \/ (result = "error" /\ (~required \/ Fault = "skip"))
Review ==
    /\ phase = "live"
    /\ voice' \in Results
    /\ words' \in (IF words = "pass" THEN {"pass"} ELSE Results)
    /\ phase' = IF Accept(voice') /\ Accept(words') THEN "handoff" ELSE "drop"
    /\ UNCHANGED <<played, required>>
Rearm ==
    /\ phase # "live" /\ phase' = "live" /\ played' = FALSE /\ required' = FALSE
    /\ words' = "pending" /\ voice' = "pending"
Next == Frame \/ Probe \/ Review \/ Rearm
PlaybackVerified ==
    phase = "handoff" /\ played => voice = "pass" /\ words = "pass"
NegativeBlocks ==
    phase = "handoff" => voice # "miss" /\ words # "miss"
====
