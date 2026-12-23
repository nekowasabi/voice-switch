---- MODULE AutoWakeLifecycle ----
CONSTANTS MicMode, FaultFilter
VARIABLES phase, mic, capture, spoken, obs, probe, resumed, quoteCtx, endReason, fault
vars == <<phase, mic, capture, spoken, obs, probe, resumed, quoteCtx, endReason, fault>>
Phases == {"idle", "listening", "recording", "stopping", "post_gate",
           "deliver_merge", "deliver_handoff", "done_paste", "done_history", "done_dropped"}
Mics == {"none", "good", "noisy"}
Captures == {"none", "direct"}
Spoken == {"none", "body", "body_stop", "body_short_stop", "body_quoted_stop", "body_correction"}
ObsStates == {"ready", "missing_window", "silero_failed"}
ProbeStates == {"idle", "inflight", "stale_late"}
ResumedStates == {"clear", "suspect", "confirmed"}
QuoteStates == {"clear", "open", "closed", "unknown"}
EndReasons == {"none", "stop", "key", "silence", "max_sec", "cancel"}
Faults == {"none", "early_silence", "stop_vad_missed", "stop_resumed_drop", "silero_tail_resumed_drop",
           "mid_speech_probe_storm", "short_tail_stop_missed", "silero_stale_queue", "gate_false_drop",
           "merge_garbled", "quote_stop_bypass", "wait_body_hang", "silero_permanent_degrade", "pending_blocks_limit", "stop_tail_hallucination"}
Allow(modes, f) == MicMode \in modes /\ FaultFilter \in {"all", f}
Init ==
    /\ phase = "idle" /\ mic = "none" /\ capture = "none" /\ spoken = "none" /\ obs = "ready"
    /\ probe = "idle" /\ resumed = "clear" /\ quoteCtx = "clear" /\ endReason = "none" /\ fault = "none"
AutoWakeStart ==
    /\ phase = "idle" /\ phase' = "listening" /\ mic' \in {"good", "noisy"} /\ spoken' = "body"
    /\ UNCHANGED <<capture, obs, probe, resumed, quoteCtx, endReason, fault>>
ConfirmAuto ==
    /\ phase = "listening" /\ phase' = "recording"
    /\ UNCHANGED <<mic, capture, spoken, obs, probe, resumed, quoteCtx, endReason, fault>>
StartDirect ==
    /\ phase = "recording" /\ capture = "none" /\ fault = "none" /\ capture' = "direct"
    /\ UNCHANGED <<phase, mic, spoken, obs, probe, resumed, quoteCtx, endReason, fault>>
ObsWindowGap ==
    /\ phase \in {"listening", "recording", "stopping"} /\ obs = "ready" /\ obs' = "missing_window"
    /\ UNCHANGED <<phase, mic, capture, spoken, probe, resumed, quoteCtx, endReason, fault>>
ObsWindowResume ==
    /\ obs = "missing_window" /\ obs' = "ready"
    /\ UNCHANGED <<phase, mic, capture, spoken, probe, resumed, quoteCtx, endReason, fault>>
StartStopProbe == /\ phase \in {"recording", "stopping"} /\ probe = "idle" /\ fault = "none" /\ probe' = "inflight" /\ UNCHANGED <<phase, mic, capture, spoken, obs, resumed, quoteCtx, endReason, fault>>
FinishStopProbe == /\ probe = "inflight" /\ probe' = "idle" /\ UNCHANGED <<phase, mic, capture, spoken, obs, resumed, quoteCtx, endReason, fault>>
SpeakStopWord == /\ phase = "recording" /\ spoken = "body" /\ fault = "none" /\ spoken' = "body_stop" /\ UNCHANGED <<phase, mic, capture, obs, probe, resumed, quoteCtx, endReason, fault>>
SpeakShortStop == /\ phase = "recording" /\ spoken = "body" /\ fault = "none" /\ spoken' = "body_short_stop" /\ UNCHANGED <<phase, mic, capture, obs, probe, resumed, quoteCtx, endReason, fault>>
SpeakQuotedStop == /\ phase = "recording" /\ spoken = "body" /\ fault = "none" /\ spoken' = "body_quoted_stop" /\ quoteCtx' \in {"open", "closed", "unknown"} /\ UNCHANGED <<phase, mic, capture, obs, probe, resumed, endReason, fault>>
SpeakCorrection == /\ phase = "stopping" /\ spoken \in {"body_stop", "body_short_stop"} /\ fault = "none" /\ spoken' = "body_correction" /\ resumed' = "suspect" /\ UNCHANGED <<phase, mic, capture, obs, probe, quoteCtx, endReason, fault>>
DetectStopCandidate == /\ phase = "recording" /\ spoken \in {"body_stop", "body_short_stop"} /\ fault = "none" /\ phase' = "stopping" /\ probe' = "idle" /\ UNCHANGED <<mic, capture, spoken, obs, resumed, quoteCtx, endReason, fault>>
SuspectTransient == /\ phase = "stopping" /\ resumed = "clear" /\ resumed' = "suspect" /\ UNCHANGED <<phase, mic, capture, spoken, obs, probe, quoteCtx, endReason, fault>>
ClearSuspect == /\ phase = "stopping" /\ spoken \in {"body_stop", "body_short_stop"} /\ resumed = "suspect" /\ resumed' = "clear" /\ UNCHANGED <<phase, mic, capture, spoken, obs, probe, quoteCtx, endReason, fault>>
ConfirmCorrection == /\ phase = "stopping" /\ spoken = "body_correction" /\ phase' = "recording" /\ spoken' = "body" /\ resumed' = "confirmed" /\ UNCHANGED <<mic, capture, obs, probe, quoteCtx, endReason, fault>>
ConfirmStopWord == /\ phase = "stopping" /\ resumed = "clear" /\ probe = "idle" /\ quoteCtx = "clear" /\ spoken \in {"body_stop", "body_short_stop"} /\ phase' = "post_gate" /\ endReason' = "stop" /\ UNCHANGED <<mic, capture, spoken, obs, probe, resumed, quoteCtx, fault>>
StopMissedByHighVAD ==
    /\ Allow({"legacy"}, "stop_vad_missed") /\ mic = "noisy" /\ phase = "recording" /\ spoken = "body_stop"
    /\ fault = "none" /\ fault' = "stop_vad_missed" /\ UNCHANGED <<phase, mic, capture, spoken, obs, probe, resumed, quoteCtx, endReason>>
StopDroppedByResumedAt ==
    /\ Allow({"legacy"}, "stop_resumed_drop") /\ mic = "noisy" /\ phase = "recording" /\ spoken = "body_stop"
    /\ fault = "none" /\ fault' = "stop_resumed_drop" /\ UNCHANGED <<phase, mic, capture, spoken, obs, probe, resumed, quoteCtx, endReason>>
SileroTailResumedDrop ==
    /\ Allow({"legacy"}, "silero_tail_resumed_drop") /\ mic = "noisy" /\ phase = "stopping" /\ spoken \in {"body_stop", "body_short_stop"}
    /\ fault = "none" /\ phase' = "recording" /\ resumed' = "confirmed" /\ fault' = "silero_tail_resumed_drop"
    /\ UNCHANGED <<mic, capture, spoken, obs, probe, quoteCtx, endReason>>
MidSpeechProbeStorm ==
    /\ Allow({"legacy"}, "mid_speech_probe_storm")
    /\ mic = "noisy" /\ phase = "recording" /\ spoken = "body" /\ probe = "idle" /\ fault = "none"
    /\ probe' = "stale_late" /\ fault' = "mid_speech_probe_storm" /\ UNCHANGED <<phase, mic, capture, spoken, obs, resumed, quoteCtx, endReason>>
ShortTailStopMissed ==
    /\ Allow({"legacy"}, "short_tail_stop_missed") /\ mic = "noisy" /\ phase = "recording" /\ spoken = "body_short_stop"
    /\ fault = "none" /\ fault' = "short_tail_stop_missed" /\ UNCHANGED <<phase, mic, capture, spoken, obs, probe, resumed, quoteCtx, endReason>>
SileroStaleQueue ==
    /\ Allow({"legacy"}, "silero_stale_queue") /\ phase \in {"listening", "recording"} /\ obs = "ready"
    /\ fault = "none" /\ obs' = "silero_failed" /\ fault' = "silero_stale_queue" /\ UNCHANGED <<phase, mic, capture, spoken, probe, resumed, quoteCtx, endReason>>
QuoteStopBypass ==
    /\ Allow({"legacy"}, "quote_stop_bypass") /\ phase = "recording" /\ spoken = "body_quoted_stop" /\ quoteCtx \in {"open", "closed"}
    /\ fault = "none" /\ phase' = "post_gate" /\ endReason' = "stop" /\ fault' = "quote_stop_bypass"
    /\ UNCHANGED <<mic, capture, spoken, obs, probe, resumed, quoteCtx>>
WaitBodyHang ==
    /\ Allow({"legacy"}, "wait_body_hang") /\ mic = "noisy" /\ phase = "listening" /\ fault = "none"
    /\ fault' = "wait_body_hang" /\ UNCHANGED <<phase, mic, capture, spoken, obs, probe, resumed, quoteCtx, endReason>>
SileroFailTransient ==
    /\ Allow({"legacy"}, "silero_permanent_degrade") /\ phase \in {"listening", "recording"} /\ obs = "ready" /\ fault = "none"
    /\ obs' = "silero_failed" /\ UNCHANGED <<phase, mic, capture, spoken, probe, resumed, quoteCtx, endReason, fault>>
PendingBlocksLimit ==
    /\ Allow({"legacy"}, "pending_blocks_limit") /\ phase \in {"recording", "stopping"} /\ probe = "inflight" /\ fault = "none"
    /\ fault' = "pending_blocks_limit" /\ UNCHANGED <<phase, mic, capture, spoken, obs, probe, resumed, quoteCtx, endReason>>
EndByEarlySilence ==
    /\ Allow({"legacy"}, "early_silence") /\ mic = "noisy" /\ phase \in {"listening", "recording"} /\ fault = "none"
    /\ phase' = "post_gate" /\ endReason' = "silence" /\ fault' = "early_silence" /\ UNCHANGED <<mic, capture, spoken, obs, probe, resumed, quoteCtx>>
EndByNormalSilence ==
    /\ phase \in {"listening", "recording"} /\ (spoken \in {"body", "body_quoted_stop"} \/ fault \in {"stop_vad_missed", "stop_resumed_drop", "short_tail_stop_missed"})
    /\ phase' = "post_gate" /\ endReason' = "silence" /\ UNCHANGED <<mic, capture, spoken, obs, probe, resumed, quoteCtx, fault>>
EndByFinishKey ==
    /\ phase \in {"listening", "recording", "stopping"} /\ phase' = "post_gate" /\ endReason' = "key"
    /\ UNCHANGED <<mic, capture, spoken, obs, probe, resumed, quoteCtx, fault>>
EndByMaxSeconds ==
    /\ phase \in {"listening", "recording"} /\ probe = "idle" /\ fault = "none" /\ phase' = "post_gate" /\ endReason' = "max_sec"
    /\ UNCHANGED <<mic, capture, spoken, obs, probe, resumed, quoteCtx, fault>>
CancelOrReplace ==
    /\ phase \in {"listening", "recording", "stopping"} /\ fault = "none" /\ phase' = "done_dropped" /\ endReason' = "cancel"
    /\ UNCHANGED <<mic, capture, spoken, obs, probe, resumed, quoteCtx, fault>>
GatePassToMerge ==
    /\ phase = "post_gate" /\ capture = "direct" /\ phase' = "deliver_merge" /\ UNCHANGED <<mic, capture, spoken, obs, probe, resumed, quoteCtx, endReason, fault>>
GatePassToHandoff ==
    /\ phase = "post_gate" /\ capture = "none" /\ phase' = "deliver_handoff" /\ UNCHANGED <<mic, capture, spoken, obs, probe, resumed, quoteCtx, endReason, fault>>
GateFalseDropByLevel ==
    /\ Allow({"legacy"}, "gate_false_drop") /\ mic = "noisy" /\ phase = "post_gate" /\ fault = "none"
    /\ phase' = "done_dropped" /\ fault' = "gate_false_drop" /\ UNCHANGED <<mic, capture, spoken, obs, probe, resumed, quoteCtx, endReason>>
MergeDeliver ==
    /\ phase = "deliver_merge" /\ phase' = (IF endReason \in {"stop", "key"} THEN "done_paste" ELSE "done_history")
    /\ UNCHANGED <<mic, capture, spoken, obs, probe, resumed, quoteCtx, endReason, fault>>
MergeGarbled ==
    /\ Allow({"legacy"}, "merge_garbled") /\ phase = "deliver_merge" /\ fault = "none"
    /\ phase' = (IF endReason \in {"stop", "key"} THEN "done_paste" ELSE "done_history") /\ fault' = "merge_garbled"
    /\ UNCHANGED <<mic, capture, spoken, obs, probe, resumed, quoteCtx, endReason>>
MergeStopHallucination ==
    /\ Allow({"legacy"}, "stop_tail_hallucination") /\ phase = "deliver_merge" /\ endReason = "stop" /\ fault = "none"
    /\ phase' = "done_paste" /\ fault' = "stop_tail_hallucination" /\ UNCHANGED <<mic, capture, spoken, obs, probe, resumed, quoteCtx, endReason>>
HandoffDeliver ==
    /\ phase = "deliver_handoff" /\ phase' = (IF endReason \in {"stop", "key"} THEN "done_paste" ELSE "done_history")
    /\ UNCHANGED <<mic, capture, spoken, obs, probe, resumed, quoteCtx, endReason, fault>>
ResetToIdle ==
    /\ phase \in {"done_paste", "done_history", "done_dropped"} /\ phase' = "idle" /\ mic' = "none" /\ capture' = "none"
    /\ spoken' = "none" /\ probe' = "idle" /\ resumed' = "clear" /\ quoteCtx' = "clear" /\ endReason' = "none"
    /\ obs' = (IF obs = "silero_failed" THEN "silero_failed" ELSE "ready")
    /\ fault' = (IF obs = "silero_failed" /\ Allow({"legacy"}, "silero_permanent_degrade") THEN "silero_permanent_degrade" ELSE fault)
Next == AutoWakeStart \/ ConfirmAuto \/ StartDirect \/ ObsWindowGap \/ ObsWindowResume \/ StartStopProbe \/ FinishStopProbe
     \/ SpeakStopWord \/ SpeakShortStop \/ SpeakQuotedStop \/ SpeakCorrection \/ DetectStopCandidate \/ SuspectTransient \/ ClearSuspect
     \/ ConfirmCorrection \/ ConfirmStopWord \/ StopMissedByHighVAD \/ StopDroppedByResumedAt \/ SileroTailResumedDrop
     \/ MidSpeechProbeStorm \/ ShortTailStopMissed \/ SileroStaleQueue \/ QuoteStopBypass \/ WaitBodyHang \/ SileroFailTransient
     \/ PendingBlocksLimit \/ EndByEarlySilence \/ EndByNormalSilence \/ EndByFinishKey \/ EndByMaxSeconds \/ CancelOrReplace
     \/ GatePassToMerge \/ GatePassToHandoff \/ GateFalseDropByLevel \/ MergeDeliver \/ MergeGarbled \/ MergeStopHallucination \/ HandoffDeliver \/ ResetToIdle
TypeOK == MicMode \in {"current", "ideal", "legacy"} /\ FaultFilter \in {"all"} \cup Faults
       /\ phase \in Phases /\ mic \in Mics /\ capture \in Captures /\ spoken \in Spoken /\ obs \in ObsStates
       /\ probe \in ProbeStates /\ resumed \in ResumedStates /\ quoteCtx \in QuoteStates /\ endReason \in EndReasons /\ fault \in Faults
MicIndependentAutoWake == fault = "none"
CleanIdleReset == (phase = "idle") => (capture = "none" /\ spoken = "none" /\ probe = "idle" /\ resumed = "clear" /\ quoteCtx = "clear" /\ endReason = "none" /\ obs = "ready")
NoQuoteOrCorrectionCut == (endReason = "stop") => (quoteCtx = "clear" /\ spoken \in {"body_stop", "body_short_stop"} /\ resumed = "clear" /\ probe # "stale_late")
NoEarlySilence == fault # "early_silence"
NoStopVadMiss == fault # "stop_vad_missed"
NoStopResumedDrop == fault # "stop_resumed_drop"
NoSileroTailResumedDrop == fault # "silero_tail_resumed_drop"
NoMidSpeechProbeStorm == fault # "mid_speech_probe_storm"
NoShortTailStopMiss == fault # "short_tail_stop_missed"
NoSileroStaleQueue == fault # "silero_stale_queue"
NoGateFalseDrop == fault # "gate_false_drop"
NoGarbledMerge == fault # "merge_garbled"
NoQuoteStopBypass == fault # "quote_stop_bypass"
NoWaitBodyHang == fault # "wait_body_hang"
NoSileroPermanentDegrade == fault # "silero_permanent_degrade"
NoPendingBlocksLimit == fault # "pending_blocks_limit"
NoStopTailHallucination == fault # "stop_tail_hallucination"
====
