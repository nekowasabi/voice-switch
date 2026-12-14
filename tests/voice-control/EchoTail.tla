---- MODULE EchoTail ----
EXTENDS Naturals
CONSTANT Fault
\* The extra path check covers 30 ms mic frames after a verified delayed playback.
\* ReferenceGap owns level-based suppression. A missing packet alone cannot establish a new path.
VARIABLES remaining, unrelated, decision
vars == <<remaining, unrelated, decision>>
Clear ==
    /\ remaining' = 0 /\ unrelated' = 0 /\ decision' = "pass"
Init == remaining = 0 /\ unrelated = 0 /\ decision = "pass"
Observe ==
    /\ remaining' = 50 /\ unrelated' = 0 /\ decision' = "track"
Voice ==
    IF Fault = "voice" /\ remaining > 1
    THEN /\ remaining' = remaining - 1 /\ unrelated' = unrelated /\ decision' = "lost"
    ELSE Clear
Silence ==
    IF remaining <= 1 THEN Clear
    ELSE /\ remaining' = remaining - 1 /\ UNCHANGED unrelated /\ decision' = "pass"
Mismatch ==
    IF remaining <= 1 \/ (unrelated >= 5 /\ Fault # "hold") THEN Clear
    ELSE /\ remaining' = remaining - 1 /\ unrelated' = unrelated + 1 /\ decision' = "pass"
Periodic ==
    IF Fault = "tone" /\ remaining > 1
    THEN /\ remaining' = remaining - 1 /\ unrelated' = 0 /\ decision' = "lost"
    ELSE Mismatch
SharpEcho ==
    IF remaining <= 1 /\ Fault # "expire" THEN Clear
    ELSE /\ remaining' = IF remaining > 0 THEN remaining - 1 ELSE 0
         /\ unrelated' = 0 /\ decision' = "echo"
Reset == Clear
Next == Observe \/ Voice \/ Silence \/ Mismatch \/ Periodic \/ SharpEcho \/ Reset
Bounded == remaining \in 0..50 /\ unrelated \in 0..5
LocalPreserved == decision # "lost"
OnlyRecent == decision = "echo" => remaining > 0
====
