---- MODULE Trigger ----
EXTENDS Naturals
\* Listener.consume and LatestRecognition. One live job and one delayed result.
\* Tags are equality classes relative to the current mic, session and request.
\* HUD is the requested phase before delivery/notice overlays, not a display clock.
CONSTANT Omit
VARIABLES mode, hud, probe, check, late, cancel, cause, samples
Capturing == {"pending", "auto", "record"}
Automatic == {"pending", "auto"}
Old == {"generation", "session", "sequence", "speech", "oldKey"}
CanCut == check \in {"running", "heard", "ready"}
Detached == IF CanCut \/ late # "none" THEN "session" ELSE "none"
CaptureHUD(m, c) == IF m = "pending" THEN "mic" ELSE
    IF c \in {"heard", "ready"} THEN "stopping" ELSE m

\* Track only the checked suffix: one unit of body and one stop word.
\* A third unit represents any silence arriving while recognition runs.
AtCheck == 2
Drop == 1 + (IF Omit = "tail" THEN 0 ELSE samples - AtCheck)

Show(next, why) ==
    /\ mode' = next /\ cause' = why
    /\ hud' = CASE next = "idle" -> "hidden"
                [] next \in {"pending", "preview"} \/ (next = "wait" /\ Omit = "ack") -> "mic"
                [] next = "ended" -> "processing"
                [] OTHER -> next
Reset(next, why) ==
    /\ Show(next, why) /\ cancel' = FALSE
    /\ probe' = "none" /\ check' = "none"
    /\ samples' = IF next = "ended" /\ samples >= AtCheck THEN samples - Drop ELSE 0
Init ==
    /\ mode = "idle" /\ hud = "hidden" /\ cause = "none" /\ samples = 0
    /\ probe = "none" /\ check = "none" /\ late = "none" /\ cancel = FALSE

\* Wake probes run while idle or during an automatic recording.
Probe ==
    /\ mode \in Automatic \cup {"idle", "preview"} /\ probe = "none"
    /\ probe' = "running" /\ UNCHANGED <<mode, hud, check, late, cancel, cause, samples>>
\* A shared prefix or a predicted word while Silero still hears voice needs a gap.
\* Speech cancels its reuse, even when the recognizer already returned the full word.
Unsettled == {"prefix", "midword"}
Wake ==
    /\ probe # "none"
    /\ \E w \in (IF probe = "held" THEN {"gap", "resume"} ELSE Unsettled \cup {"miss", "word", "body"}) :
        IF (probe = "obsolete" /\ Omit # "generation") \/ w \in {"miss", "resume"}
           \/ (w \in Unsettled /\ Omit # "gap")
        THEN /\ probe' = IF w \in Unsettled /\ probe = "running" THEN "held" ELSE "none"
             /\ UNCHANGED <<mode, hud, check, late, cancel, cause, samples>>
        ELSE /\ Reset(IF w = "body" THEN "record" ELSE "wait", IF probe = "obsolete" THEN "generation" ELSE w)
             /\ late' = Detached
Shortcut ==
    /\ mode \in Automatic \cup {"idle", "preview"} /\ ~cancel
    /\ Reset(IF Omit = "shortcut" /\ mode \in Automatic THEN "record" ELSE "wait", "shortcut")
    /\ late' = Detached
FinishKey ==
    /\ mode \in Capturing \cup {"wait"} /\ (~cancel \/ Omit = "finish")
    /\ \E old \in BOOLEAN : IF old /\ Omit # "oldKey"
       THEN UNCHANGED <<mode, hud, probe, check, late, cancel, cause, samples>>
       ELSE /\ Reset("ended", IF old THEN "oldKey" ELSE IF cancel THEN "cancel" ELSE IF mode = "wait" THEN "empty" ELSE "finish") /\ late' = Detached
\* The first score can light the mic but never opens or confirms an automatic capture.
Preview ==
    /\ mode = "idle" /\ probe = "none"
    /\ Show(IF Omit = "onset" THEN "auto" ELSE "preview", "onset")
    /\ UNCHANGED <<probe, check, late, cancel, samples>>

Speech ==
    /\ mode \in {"idle", "preview", "wait"} /\ probe = "none" /\ ~cancel
    /\ Show(IF mode = "wait" THEN "record" ELSE "pending", "voice")
    /\ UNCHANGED <<probe, check, late, cancel, samples>>
ConfirmAuto ==
    /\ mode = "pending" /\ mode' = "auto" /\ cause' = "agreed"
    /\ hud' = CaptureHUD("auto", check)
    /\ UNCHANGED <<probe, check, late, cancel, samples>>

\* A closed utterance can supersede a window check even before the latter returns.
Submit ==
    /\ mode \in Capturing /\ probe = "none" /\ samples' = AtCheck
    /\ check' = "running" /\ late' = IF CanCut THEN "sequence" ELSE late
    /\ hud' = CaptureHUD(mode, "running")
    /\ UNCHANGED <<mode, probe, cancel, cause>>

\* "quoted" has more words after the stop phrase. Recognition failure is "none".
\* "heard" is a candidate with known timing but too little silence to confirm it.
Result ==
    /\ check = "running"
    /\ check' \in {"none", "quoted", "heard", "ready"}
    /\ samples' = IF check' \in {"none", "quoted"} THEN 0 ELSE samples
    /\ hud' = IF check' = "heard" /\ mode # "pending" /\ Omit = "provisional"
              THEN "processing" ELSE CaptureHUD(mode, check')
    /\ UNCHANGED <<mode, probe, late, cancel, cause>>

Silence ==
    /\ CanCut /\ (samples = AtCheck \/ check = "heard")
    /\ samples' = AtCheck + 1 /\ check' = IF check = "heard" THEN "ready" ELSE check
    /\ UNCHANGED <<mode, hud, probe, late, cancel, cause>>

Resume ==
    /\ CanCut /\ check' = "none" /\ late' = "speech" /\ samples' = 0
    /\ hud' = CaptureHUD(mode, "none")
    /\ UNCHANGED <<mode, probe, cancel, cause>>

\* Escape is captured only in a requested session. It can race a queued result.
Escape ==
    /\ mode \in {"wait", "record"} /\ ~cancel /\ cancel' = TRUE
    /\ UNCHANGED <<mode, hud, probe, check, late, cause, samples>>
Abort ==
    /\ cancel /\ Reset("idle", "cancel")
    /\ late' = Detached

\* A late cut can arrive on either side of the current one. Taking it consumes
\* only that result, leaving the replacement and its HUD untouched.
Cut ==
    /\ \E tag \in {check, late} :
        /\ tag \in Old \cup {"ready", "quoted"}
        /\ late' = IF tag = late THEN "none" ELSE late
        /\ IF mode \in Capturing /\ tag \in {"ready", Omit} /\ (~cancel \/ Omit = "cancel")
           THEN Reset("ended", IF cancel THEN "cancel" ELSE tag)
           ELSE /\ check' = IF tag = "quoted" THEN "none" ELSE check
                /\ UNCHANGED <<mode, hud, probe, cancel, cause, samples>>

\* Waiting times out without text. Normal silence cannot finish a pending check.
Timeout ==
    /\ mode \in Capturing \cup {"wait", "ended", "preview"} /\ check = "none" /\ ~cancel /\ probe = "none"
    /\ Reset("idle", "timeout") /\ late' = Detached
Restart ==
    /\ mode # "idle" \/ probe \in {"running", "held"}
    /\ Show("idle", "restart") /\ cancel' = FALSE /\ check' = "none" /\ samples' = 0
    /\ probe' = IF probe = "running" THEN "obsolete" ELSE "none"
    /\ late' = IF Detached = "none" THEN "none" ELSE "generation"

Next == Probe \/ Wake \/ Preview \/ Shortcut \/ FinishKey \/ Speech \/ ConfirmAuto
        \/ Submit \/ Result \/ Silence \/ Resume
        \/ Escape \/ Abort \/ Cut \/ Timeout \/ Restart

OnlyCurrent == cause \notin Old
WakeBoundary ==
    /\ (mode = "wait" => cause \in {"word", "gap", "shortcut"})
    /\ (mode = "record" => cause \in {"body", "voice"})
StopBoundary == mode = "ended" => cause # "quoted"
CancelWins == mode = "ended" => cause # "cancel"
BodyIntact == mode = "ended" /\ cause = "ready" => samples = 1
RecordingHUD ==
    /\ (cause = "onset" => mode = "preview")
    /\ (mode \in {"pending", "preview"} <=> hud = "mic") /\ (mode = "wait" <=> hud = "wait")
    /\ (mode = "idle" <=> hud = "hidden")
    /\ (mode = "ended" <=> hud = "processing")
    /\ (mode \in {"auto", "record"} /\ check \in {"heard", "ready"} <=> hud = "stopping")
    /\ (mode \in {"auto", "record"} /\ check \notin {"heard", "ready"} => hud = mode)
    /\ (check # "none" => mode \in Capturing)
====
