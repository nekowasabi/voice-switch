---- MODULE PlaybackCheck ----
\* Automatic recording after a positive start. Speaker checks are separate in AudioGate.
CONSTANT Fault
VARIABLES phase, played, required, words, voice, independent
Results == {"pass", "miss", "error"}
Ready == ~required \/ independent \/ Fault = "tail"
Init ==
    /\ phase = "live" /\ played = FALSE /\ required = FALSE
    /\ words = "pending" /\ voice = "pending" /\ independent = FALSE
Frame ==
    /\ phase = "live"
    /\ \E active \in BOOLEAN :
        /\ played' = (played \/ active)
        /\ required' = (active \/ (required /\ Fault # "forget"))
    /\ independent' \in (IF independent THEN {TRUE} ELSE BOOLEAN)
    /\ UNCHANGED <<phase, words, voice>>
Probe ==
    /\ phase = "live" /\ Ready /\ words \in {"pending", "miss"}
    /\ words' \in Results
    /\ UNCHANGED <<phase, played, required, voice, independent>>
Accept(result) == result = "pass" \/ (result = "error" /\ (~required \/ Fault = "skip"))
Review ==
    /\ phase = "live"
    /\ voice' \in Results
    /\ words' \in (IF words = "pass" THEN {"pass"} ELSE Results)
    /\ phase' = IF Ready /\ Accept(voice') /\ Accept(words') THEN "handoff" ELSE "drop"
    /\ UNCHANGED <<played, required, independent>>
Wake ==
    /\ phase = "live" /\ (Ready \/ Fault = "promote")
    /\ phase' = "wake"
    /\ UNCHANGED <<played, required, words, voice, independent>>
Rearm ==
    /\ phase # "live" /\ phase' = "live" /\ played' = FALSE /\ required' = FALSE
    /\ words' = "pending" /\ voice' = "pending" /\ independent' = FALSE
Next == Frame \/ Probe \/ Review \/ Wake \/ Rearm
NoPlaybackWake == phase = "wake" /\ played => independent
PlaybackVerified ==
    phase = "handoff" /\ played => independent /\ voice = "pass" /\ words = "pass"
NegativeBlocks ==
    phase = "handoff" => voice # "miss" /\ words # "miss"
====
