---- MODULE StopRecovery ----
EXTENDS Naturals
\* One automatic recording, an accepted terminal word, and 30 ms audio frames.
\* weak = variable non-speech energy above a low release threshold.
\* Silero has settled by frame 4. A new voice can return on frame 7.
CONSTANT Fault
VARIABLES scene, frame, state, deliveries, interrupted
vars == <<scene, frame, state, deliveries, interrupted>>
Positive == {"quiet", "weak", "repeat", "transients"}
Init ==
    /\ scene \in Positive \cup {"correction", "quoted", "playback", "cancel", "lateVoice", "miss"}
    /\ frame = 0 /\ state = "recording" /\ deliveries = 0 /\ interrupted = FALSE

Tick ==
    /\ frame < 15 /\ frame' = frame + 1 /\ UNCHANGED scene
    /\ LET revoke == frame' = 7 /\ scene \in {"correction", "cancel", "lateVoice"}
           edge == scene \in {"transients", "lateVoice", "miss"} /\ frame' \in {2, 4}
           retry == frame' = 8 /\ scene \in {"transients", "lateVoice", "miss"}
           valid == scene \notin {"quoted", "playback"} /\ ~interrupted
           result == frame' = 1 \/ (scene = "repeat" /\ frame' \in {4, 8, 12})
                     \/ (scene = "correction" /\ frame' = 8) \/ retry
           quiet == scene = "quiet" \/ (Fault # "energyOnly" /\ frame' >= 4)
           lost == Fault = "discard" /\ frame' = 5
           ready == state = "candidate" /\ quiet /\ frame' >= (IF Fault = "rush" THEN 3 ELSE 9)
           finish == ready \/ (Fault = "unverified" /\ state = "checking")
        IN /\ interrupted' = (interrupted \/ revoke)
           /\ state' = CASE state = "ended" -> "ended"
                        [] revoke \/ lost \/ (retry /\ scene = "miss") -> "recording"
                        [] edge -> IF Fault = "flash" /\ state = "checking" THEN "recording" ELSE "checking"
                        [] finish -> "ended"
                        [] result /\ (valid \/ Fault = "stale") -> "candidate"
                        [] OTHER -> state
           /\ deliveries' = deliveries + (IF state' = "ended" /\
                 (state # "ended" \/ (Fault = "twice" /\ result)) THEN 1 ELSE 0)
Next == Tick \/ (frame = 15 /\ UNCHANGED vars)
Progress == frame = 15 /\ scene \in Positive => state = "ended" /\ deliveries = 1
Stable == scene \in Positive /\ frame > 0 => state # "recording"
Safe == scene \notin Positive => deliveries = 0
Verified == scene \in {"transients", "lateVoice", "miss"} /\ frame < 8 => deliveries = 0
Fresh == interrupted => state = "recording"
Once == deliveries <= 1
====
