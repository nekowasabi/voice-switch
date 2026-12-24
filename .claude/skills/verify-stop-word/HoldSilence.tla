---- MODULE HoldSilence ----
EXTENDS Naturals
\* When silence may end a recording whose stop can be taken back: StopHold.settled and StopHold.startListening in
\* MacDictationSession.swift, `listened` in Listener.consume. One step is one frame. A listening may take any time.
CONSTANTS Window,    \* StopHold.windows[0] in frames
          Last,      \* frames explored
          Repaired,  \* FALSE = the code. TRUE = a proposed repair, see SKILL.md
          StopWords  \* the config names a stop word
VARIABLES now, voiceEnd, covered, listening \* listening: how many frames the running one covers, 0 = none runs
vars == <<now, voiceEnd, covered, listening>>

Init == now = 1 /\ voiceEnd = 1 /\ covered = 0 /\ listening = 0

\* The order inside a frame: observe, finishListening, startListening.
Frame(voice, finished) ==
    /\ now < Last /\ now' = now + 1
    /\ finished => listening > 0
    /\ voiceEnd' = IF voice THEN now' ELSE voiceEnd
    /\ covered' = IF finished THEN listening ELSE covered
    /\ LET free == listening = 0 \/ finished
           due == now' - voiceEnd' < Window \/ (Repaired /\ covered' < voiceEnd')
       IN listening' = IF StopWords /\ free /\ ~voice /\ due THEN now' ELSE IF finished THEN 0 ELSE listening
End == now = Last /\ UNCHANGED vars
Next == (\E voice, finished \in BOOLEAN : Frame(voice, finished)) \/ End
Spec == Init /\ [][Next]_vars

Settled == listening = 0 /\ (covered >= voiceEnd \/ (Repaired /\ ~StopWords))
\* Broken where nothing runs, nothing starts before new voice, and silence still may not end the recording.
SilenceEnds == listening = 0 /\ now - voiceEnd >= Window => Settled
====
