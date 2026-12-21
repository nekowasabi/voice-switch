---- MODULE DictationOutput ----
CONSTANT Hazard

\* One recording from its start to the place its text ends up, then the next one. "mode" is Superwhisper's
\* active mode and outlives a recording: "paste" pastes by itself (key default), "nopaste" leaves the paste
\* to voice-switch (key input, dictation.pasteMode). Hazard "none" is the design; every other value turns on
\* one path the code has today and names the rule it breaks (the DictationOutput.*.cfg files).
VARIABLES phase, start, direct, end, mode, armed, mashed, out
vars == <<phase, start, direct, end, mode, armed, mashed, out>>
Hazards == {"none", "nofix", "drift", "mash", "overlap", "noresult", "typing", "noactivation"}

Init ==
    /\ phase = "idle" /\ start = "none" /\ direct = FALSE /\ end = "none"
    /\ mode \in {"paste", "nopaste"} /\ armed = FALSE /\ mashed = FALSE /\ out = "none"

\* Hotkeys.handle passes the toggle key on while no tap is armed: Superwhisper records by itself.
\* Assumed from three observed runs (2026-12-20): its app activation then selects the auto-paste mode.
ManualStart ==
    /\ phase = "idle" /\ phase' = "recording" /\ start' = "manual"
    /\ mode' \in (IF Hazard = "noactivation" THEN {mode, "paste"} ELSE {"paste"})
    /\ UNCHANGED <<direct, end, armed, mashed, out>>

\* Listener.consume opens a session and armRecordingKeys arms the tap. WakeCapture may start a direct
\* Superwhisper recording; DirectRecording.record then switches to the no-paste mode (selectDedicated).
SessionStart(kind) ==
    /\ phase = "idle" /\ phase' = "recording" /\ start' = kind /\ armed' = TRUE
    /\ direct' \in BOOLEAN
    /\ mode' = IF direct' THEN "nopaste" ELSE mode
    /\ UNCHANGED <<end, mashed, out>>
WakeStart == SessionStart("wake")
AutoStart == SessionStart("auto")

\* Hotkeys.handle swallows the armed toggle key and RecordingKeys.request wakes the listener once.
KeyEnd ==
    /\ phase = "recording" /\ start \in {"wake", "auto"} /\ armed
    /\ phase' = "finishing" /\ end' = "key"
    /\ UNCHANGED <<start, direct, mode, armed, mashed, out>>

\* RecordingKeys.request: further presses before Hotkeys.end keep the first command and are swallowed too.
RepeatKey == phase = "finishing" /\ armed /\ UNCHANGED vars

\* The listener's .command branch: closeForDelivery disarms the tap (Hotkeys.end), then submit runs.
Close ==
    /\ phase = "finishing" /\ phase' = "delivering" /\ armed' = FALSE
    /\ UNCHANGED <<start, direct, end, mode, mashed, out>>

\* The same key stops Superwhisper's own recording; it pastes only in its auto-paste mode.
ManualEnd ==
    /\ phase = "recording" /\ start = "manual" /\ phase' = "done" /\ end' = "key"
    /\ out' = IF mode = "paste" THEN "pasted" ELSE "lost"
    /\ UNCHANGED <<start, direct, mode, armed, mashed>>

\* A stop word (finishStop) or silence / the time limit closes the session without a key.
End(reason) ==
    /\ phase = "recording" /\ start \in {"wake", "auto"}
    /\ phase' = "delivering" /\ end' = reason /\ armed' = FALSE
    /\ UNCHANGED <<start, direct, mode, mashed, out>>
StopWordEnd == End("stop")
QuietEnd == End("quiet")

\* submit: a stop word or the finish key promotes an automatic recording to a pasted one.
Promoted == start = "wake" \/ end \in {"key", "stop"}
\* waitForPasteIdle holds the paste while the user types; after 5 s of input pasteDictation refuses (history).
Pastes == IF Hazard = "typing" \/ mashed THEN {"pasted", "history"} ELSE {"pasted"}
Delivering == phase \in {"delivering", "running"}

\* The active mode changes while a delivery runs; the cause seen on 2026-12-20 is unknown.
Drift ==
    /\ Hazard = "drift" /\ Delivering /\ mode = "nopaste" /\ mode' = "paste"
    /\ UNCHANGED <<phase, start, direct, end, armed, mashed, out>>

\* A further press after the tap is disarmed reaches Superwhisper and starts its own recording.
Mash ==
    /\ Hazard = "mash" /\ Delivering /\ ~mashed /\ mashed' = TRUE /\ mode' = "paste"
    /\ UNCHANGED <<phase, start, direct, end, armed, out>>

\* claimLocalHistory or handoffBusy is still held by the previous recording: this one is discarded.
Busy ==
    /\ Hazard = "overlap" /\ phase = "delivering" /\ phase' = "done" /\ out' = "lost"
    /\ UNCHANGED <<start, direct, end, mode, armed, mashed>>

\* deliverMerged: WakeCapture.finish returns text only while the no-paste mode is still confirmed.
\* Without text, MergeFallback pastes what voice-switch heard for a promoted recording (history when the
\* wake-time app left the front and the recording began automatically); one that ended by itself is saved.
DirectFinish ==
    /\ phase = "delivering" /\ direct /\ phase' = "done"
    /\ \E pasted \in Pastes, moved \in BOOLEAN :
        out' = IF ~Promoted THEN "history"
               ELSE IF mode = "nopaste" /\ Hazard # "noresult" THEN pasted
               ELSE IF moved /\ start = "auto" THEN "history" ELSE pasted
    /\ UNCHANGED <<start, direct, end, mode, armed, mashed>>

\* handoff before the file is opened. A promoted recording needs the no-paste mode: the fix selects it,
\* the old code returned .notDispatched (local history for an automatic one, storeLocal paste for a wake one).
Dispatch ==
    /\ phase = "delivering" /\ ~direct
    /\ \E pasted \in Pastes :
        IF Promoted /\ mode = "paste" /\ Hazard = "nofix"
        THEN phase' = "done" /\ mode' = mode /\ out' = IF start = "auto" THEN "history" ELSE pasted
        ELSE phase' = "running" /\ out' = out /\ mode' = IF Promoted THEN "nopaste" ELSE mode
    /\ UNCHANGED <<start, direct, end, armed, mashed>>

\* handoff after Superwhisper ran: no result is .noResult with nothing stored; a promoted recording is
\* pasted by deliverWithoutAutoPaste only if the no-paste mode is still active.
Finish ==
    /\ phase = "running" /\ phase' = "done"
    /\ \E pasted \in Pastes :
        out' = IF Hazard = "noresult" THEN "lost"
               ELSE IF ~Promoted THEN "history"
               ELSE IF mode = "nopaste" THEN pasted ELSE "lost"
    /\ UNCHANGED <<start, direct, end, mode, armed, mashed>>

Again ==
    /\ phase = "done" /\ phase' = "idle" /\ start' = "none" /\ direct' = FALSE /\ end' = "none"
    /\ mashed' = FALSE /\ out' = "none"
    /\ UNCHANGED <<mode, armed>>

Next == ManualStart \/ WakeStart \/ AutoStart \/ ManualEnd \/ KeyEnd \/ RepeatKey \/ Close \/ StopWordEnd \/ QuietEnd
    \/ Drift \/ Mash \/ Busy \/ DirectFinish \/ Dispatch \/ Finish \/ Again

TypeOK ==
    /\ Hazard \in Hazards
    /\ phase \in {"idle", "recording", "finishing", "delivering", "running", "done"}
    /\ start \in {"none", "manual", "wake", "auto"} /\ end \in {"none", "key", "stop", "quiet"}
    /\ mode \in {"paste", "nopaste"} /\ out \in {"none", "pasted", "history", "lost"}
    /\ direct \in BOOLEAN /\ armed \in BOOLEAN /\ mashed \in BOOLEAN
\* Every recording's text ends up where the user can get it.
Kept == phase = "done" => out \in {"pasted", "history"}
\* A recording the user started or ended on purpose is pasted, not only saved.
Pasted == phase = "done" /\ (start \in {"manual", "wake"} \/ end \in {"key", "stop"}) => out = "pasted"
\* An automatic recording that ended by itself is saved and never pasted.
SavedQuietly == phase = "done" /\ start = "auto" /\ end = "quiet" => out = "history"
OutputOnlyAtEnd == (out # "none") = (phase = "done")
====
