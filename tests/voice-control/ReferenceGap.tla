---- MODULE ReferenceGap ----
EXTENDS Naturals
CONSTANT Fault
\* A verified playback echo loses its reference. Each input is 480 samples at 16 kHz.
\* The filter classifies the input first. Only the hold on otherwise unprotected samples is modeled.
VARIABLES remaining, quiet, muted, reason
vars == <<remaining, quiet, muted, reason>>

Release(why) ==
    /\ remaining' = 0 /\ quiet' = 0 /\ reason' = why
    /\ muted' = (Fault = "voice" /\ why = "user")

Init == remaining = 0 /\ quiet = 0 /\ muted = FALSE /\ reason = "idle"

\* The strongest matching level has reached the speech floor. Earlier quiet frames
\* may shorten the silence budget; a voiced frame clears them.
Match ==
    /\ remaining' = 50 /\ quiet' \in 0..9 /\ muted' = TRUE /\ reason' = "echo"

Missing(q) ==
    IF remaining = 0 THEN Release("unverified")
    ELSE LET run == IF q THEN quiet + 1 ELSE 0
             expired == remaining = 1 \/ (run = 10 /\ Fault # "silence")
         IN /\ remaining' = IF expired THEN 0 ELSE remaining - 1
            /\ quiet' = IF expired THEN 0 ELSE run
            /\ muted' = (Fault # "gap")
            /\ reason' = "gap"

SameLevel == Missing(FALSE)
Quiet == Missing(TRUE)
Voice == Release("user")
Reset == Release("reset")
Next == Match \/ SameLevel \/ Quiet \/ Voice \/ Reset

Bounded == remaining \in 0..50 /\ quiet \in 0..9
Unbroken == reason \in {"echo", "gap"} => muted
ReleaseInput == reason \in {"user", "reset", "unverified"} => ~muted /\ remaining = 0
====
