---- MODULE AudioGate ----
\* macOS automatic dictation, echo cancellation on. Other start and submission
\* gates are clear. Passing audio checks does not imply a paste or send.
CONSTANT Fault
VARIABLES phase, source, signal, recent, vad, body, suppressed, enrolled, speaker, agreed

\* Ground truth never feeds a guard. False positives and misses are possible.
Sources == {"video", "owner", "both", "other"}
Signals == {"missing", "quiet", "echo", "double"}
Results == {"accept", "reject", "short", "unavailable"}
Capture == {"listening", "confirmed"}
Pending == {"pending", "short", "unavailable"}
Audio == <<source, signal, recent, vad, body, suppressed>>

Init ==
    /\ phase = "idle" /\ source = "none" /\ signal = "none" /\ recent = FALSE
    /\ vad = "raw" /\ body = "raw" /\ suppressed = FALSE
    /\ enrolled = FALSE /\ speaker = "off" /\ agreed = FALSE

\* SystemAudioTap.drain nil is distinct from a silent tap. The echo and double
\* classifications include hangover. VAD controls segmentation;
\* body feeds recognition, preroll, the recording and rolling stop window.
Frame ==
    /\ phase \in Capture \cup {"idle", "opened"}
    /\ source' \in Sources /\ signal' \in Signals
    /\ LET active == signal' \in {"echo", "double"}
           mute == suppressed' /\ Fault # "mute"
       IN /\ recent' \in (IF phase = "idle" /\ ~active THEN BOOLEAN ELSE {FALSE})
          /\ suppressed' = (active /\ signal' # "double")
          /\ vad' = IF mute THEN "silence" ELSE IF active THEN "vadAudio" ELSE "raw"
          /\ body' = IF mute THEN "silence" ELSE IF active THEN "cleaned" ELSE "raw"
    /\ phase' = IF phase = "idle" THEN "candidate" ELSE IF phase = "opened" THEN "listening" ELSE phase
    /\ UNCHANGED <<enrolled, speaker, agreed>>

\* MacApp.automaticWakeBlock. recent includes HAL being unavailable.
Start ==
    /\ phase = "candidate"
    /\ LET allow == IF signal \in {"echo", "double"}
                    THEN ~suppressed \/ Fault = "echo" ELSE recent
       IN /\ phase' = IF allow THEN "opened" ELSE "blocked"
          /\ enrolled' \in (IF allow THEN BOOLEAN ELSE {FALSE})
          /\ speaker' = IF enrolled' THEN "pending" ELSE "off"
    /\ UNCHANGED <<Audio, agreed>>

\* Either check can finish first. Only current-session replies are consumed.
Words ==
    /\ phase = "listening" /\ ~agreed
    /\ agreed' = TRUE
    /\ phase' = IF ~enrolled \/ speaker = "accept" THEN "confirmed" ELSE "listening"
    /\ UNCHANGED <<Audio, enrolled, speaker>>

LiveSpeaker ==
    /\ phase = "listening" /\ speaker \in Pending
    /\ speaker' \in Results
    /\ phase' = IF speaker' = "reject" THEN "cooldown"
                ELSE IF speaker' = "accept" /\ agreed THEN "confirmed" ELSE "listening"
    /\ UNCHANGED <<Audio, enrolled, agreed>>

\* MacApp.submit rechecks even a live speaker acceptance. Only confirmed
\* recordings skip a second word check. PlaybackCheck models unavailable checks.
Stop ==
    /\ phase \in Capture /\ phase' = "review"
    /\ speaker' = IF enrolled THEN "pending" ELSE "off"
    /\ agreed' = (phase = "confirmed")
    /\ UNCHANGED <<Audio, enrolled>>

Review ==
    /\ phase = "review"
    /\ speaker' \in (IF enrolled THEN Results ELSE {"off"})
    /\ LET allowed == speaker' \in {"off", "accept"}
                      \/ (Fault = "speaker" /\ speaker' = "reject")
                      \/ (Fault = "unverified" /\ speaker' \in {"short", "unavailable"})
       IN /\ agreed' \in (IF allowed /\ ~agreed THEN BOOLEAN ELSE {agreed})
          /\ phase' = IF allowed /\ agreed' THEN "pass" ELSE "drop"
    /\ UNCHANGED <<Audio, enrolled>>

\* For a live rejection this step includes waiting for the cooldown to expire.
Rearm ==
    /\ phase \in {"blocked", "cooldown", "drop", "pass"}
    /\ phase' = "idle" /\ source' = "none" /\ signal' = "none" /\ recent' = FALSE
    /\ vad' = "raw" /\ body' = "raw" /\ suppressed' = FALSE
    /\ enrolled' = FALSE /\ speaker' = "off" /\ agreed' = FALSE

Next == Frame \/ Start \/ Words \/ LiveSpeaker \/ Stop \/ Review \/ Rearm

TypeOK ==
    /\ phase \in Capture \cup {"idle", "candidate", "opened", "blocked", "cooldown", "review", "drop", "pass"}
    /\ source \in Sources \cup {"none"} /\ signal \in Signals \cup {"none"}
    /\ recent \in BOOLEAN /\ suppressed \in BOOLEAN /\ agreed \in BOOLEAN /\ enrolled \in BOOLEAN
    /\ vad \in {"raw", "vadAudio", "silence"} /\ body \in {"raw", "cleaned", "silence"}
    /\ speaker \in Results \cup {"off", "pending"}

AudioSelection ==
    /\ suppressed = (signal = "echo")
    /\ (signal = "double" => vad = "vadAudio" /\ body = "cleaned")
    /\ (signal \in {"missing", "quiet"} => vad = "raw" /\ body = "raw")

EchoMuted == suppressed => vad = "silence" /\ body = "silence"
NoEchoStart == phase = "opened" => signal # "echo"
RawNeedsActivity == phase = "opened" /\ signal \in {"missing", "quiet"} => recent
DoubleTalkEligible == signal = "double" => phase # "blocked"
LiveConfirmation == phase \in Capture => ((phase = "confirmed") = (agreed /\ speaker \in {"off", "accept"}))
RejectStopsAudio == speaker = "reject" => phase \in {"cooldown", "drop"}
EnrolledNeedsMatch == phase = "pass" /\ enrolled => speaker = "accept"
PassNeedsWords == phase = "pass" => agreed
====
