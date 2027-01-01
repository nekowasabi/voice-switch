---- MODULE MeetPause ----
\* Pause during Google Meet (macOS). Every action is one main-thread step in Sources/voice-switch/MacApp.swift,
\* except PollRead, which runs on the mic-poll queue. The name of the Swift function is next to it.
EXTENDS TLC

VARIABLES
    inCall,    \* a browser in AppDelegate.meetBrowsers holds mic input (the world, not our view of it)
    mic,       \* ListeningPolicy.microphoneConnected: the pauseMicrophoneName mic is plugged in
    meet,      \* ListeningPolicy.meet: "idle", "blocked" or "overridden"
    userWants, \* ListeningPolicy.userWantsListening
    wanted,    \* Listener.wanted
    running,   \* Listener.running (the engine tap is open)
    retry,     \* Listener.retryScheduled: the 10 s retry timer is pending
    launching, \* captureReady is still false
    poll,      \* followMeet's answer on its way to the main thread; "stale" = meetReads moved on since it was asked
    seen,      \* ghost: the last call state the app acted on
    userOn,    \* ghost: the user's last menu/hotkey choice (starts on, as launch listens)
    resumed,   \* ghost: the user turned listening on during the current call
    alerted    \* ghost: an NSAlert told the user that start() failed (AppDelegate.fail)

vars == <<inCall, mic, meet, userWants, wanted, running, retry, launching, poll, seen, userOn, resumed, alerted>>
engine == <<wanted, running, retry>>

TypeOK ==
    /\ \A v \in {inCall, mic, userWants, wanted, running, retry, launching, seen, userOn, resumed, alerted} : v \in BOOLEAN
    /\ meet \in {"idle", "blocked", "overridden"} /\ poll \in {"none", "call", "clear", "stale"}

Init ==
    /\ inCall \in BOOLEAN /\ mic \in BOOLEAN
    /\ meet = "idle" /\ userWants = TRUE /\ wanted = FALSE /\ running = FALSE /\ retry = FALSE
    /\ launching = TRUE /\ poll = "none" /\ seen = FALSE /\ userOn = TRUE /\ resumed = FALSE /\ alerted = FALSE

\* --- ListeningPolicy ------------------------------------------------------
Should(u) == u /\ ~mic' /\ meet' # "blocked"                                \* shouldListen
OffersPause == userWants /\ (mic \/ meet # "blocked")
Configure(call) == IF ~call THEN "idle" ELSE IF meet = "idle" THEN "blocked" ELSE meet
\* activeMeetBrowser(): reads the call on the main thread, so an answer still on its way is out of date.
Read == seen' = inCall /\ poll' = IF poll = "none" THEN "none" ELSE "stale"

\* Listener.attemptStart(): start() either opens the tap and sets wanted, or
\* leaves wanted as it was (w0) and schedules the retry.
AttemptStart(w0) ==
    \/ running' = TRUE /\ wanted' = TRUE /\ retry' = retry
    \/ running' = FALSE /\ wanted' = w0 /\ retry' = TRUE

\* AppDelegate.reconcileListening(). w: Listener.wanted on entry. alert: a startError is given.
Reconcile(w, u, alert) ==
    IF w = Should(u) THEN userWants' = u /\ wanted' = w /\ running' = (w /\ running) /\ UNCHANGED <<retry, alerted>>
    ELSE IF w THEN userWants' = u /\ wanted' = FALSE /\ running' = FALSE /\ UNCHANGED <<retry, alerted>> \* stop()
    ELSE IF alert
    THEN \/ userWants' = u /\ wanted' = TRUE /\ running' = TRUE /\ UNCHANGED <<retry, alerted>>          \* start()
         \/ userWants' = FALSE /\ wanted' = FALSE /\ running' = FALSE /\ alerted' = TRUE /\ UNCHANGED retry \* it threw
    ELSE userWants' = u /\ AttemptStart(TRUE) /\ UNCHANGED alerted                                \* startRetrying()

\* --- the world ------------------------------------------------------------
Call == /\ inCall' = ~inCall /\ resumed' = FALSE
        /\ UNCHANGED <<mic, meet, userWants, engine, launching, poll, seen, userOn, alerted>>

\* --- AppDelegate.followMeet (2 s timer): asks on the mic-poll queue, then applyMeet on the main thread ---
PollRead == /\ ~launching /\ poll = "none" /\ poll' = IF inCall THEN "call" ELSE "clear"
            /\ UNCHANGED <<inCall, mic, meet, userWants, engine, launching, seen, userOn, resumed, alerted>>
PollApply ==
    /\ poll # "none" /\ poll' = "none" /\ UNCHANGED <<inCall, mic, launching, userOn, resumed>>
    /\ IF poll = "stale" THEN UNCHANGED <<meet, userWants, engine, seen, alerted>>
       ELSE meet' = Configure(poll = "call") /\ seen' = (poll = "call") /\ Reconcile(wanted, userWants, FALSE)

\* --- applicationDidFinishLaunching, after captureReady = true -------------
Launch == /\ launching /\ launching' = FALSE /\ UNCHANGED <<inCall, mic, userOn, resumed>>
          /\ Read /\ meet' = Configure(inCall) /\ Reconcile(wanted, userWants, TRUE)

\* --- Listener.watchStart: the main thread hung, so a new process starts. It gets userOn (Listener.userPaused), nothing else ---
Relaunch == /\ ~launching /\ launching' = TRUE /\ userWants' = userOn /\ meet' = "idle" /\ poll' = "none" /\ seen' = FALSE
            /\ wanted' = FALSE /\ running' = FALSE /\ retry' = FALSE /\ resumed' = FALSE /\ alerted' = FALSE
            /\ UNCHANGED <<inCall, mic, userOn>>

\* --- AppDelegate.togglePause (menu item and pause hotkey) -----------------
Toggle ==
    /\ ~launching /\ userOn' = ~OffersPause /\ UNCHANGED <<inCall, mic, launching>>
    /\ IF OffersPause
       THEN UNCHANGED <<meet, poll, seen, resumed>>
       ELSE /\ Read /\ resumed' = (resumed \/ (inCall /\ ~mic))
            /\ meet' = IF ~mic /\ Configure(inCall) = "blocked" THEN "overridden" ELSE Configure(inCall)
    /\ Reconcile(wanted, ~OffersPause, TRUE)

\* --- AppDelegate.selectDevice: stop(), then reconcile ---------------------
SelectDevice == /\ ~launching /\ UNCHANGED <<inCall, mic, launching, userOn, resumed>>
                /\ Read /\ meet' = Configure(inCall) /\ Reconcile(FALSE, userWants, TRUE)

\* --- AppDelegate.followPauseMicrophone (device-list listener) -------------
PauseMic == /\ ~launching /\ mic' = ~mic /\ UNCHANGED <<inCall, launching, userOn, resumed>>
            /\ IF mic THEN Read /\ meet' = Configure(inCall) ELSE UNCHANGED <<meet, poll, seen>>
            /\ Reconcile(wanted, userWants, FALSE)

\* --- Listener restart paths -----------------------------------------------
Rest == <<inCall, mic, meet, userWants, launching, poll, seen, userOn, resumed, alerted>>
\* Guarded by wanted: AVAudioEngineConfigurationChange, reroute, applySilent. Guarded by running: checkStall.
Restart == (wanted \/ running) /\ AttemptStart(wanted) /\ UNCHANGED Rest
\* The 10 s retry closure: retryScheduled = false; if wanted, !running { attemptStart() }.
RetryOK   == retry /\ wanted /\ ~running /\ running' = TRUE /\ wanted' = TRUE /\ retry' = FALSE /\ UNCHANGED Rest
RetryNoop == retry /\ ~(wanted /\ ~running) /\ retry' = FALSE /\ UNCHANGED <<wanted, running, Rest>>

Next == Call \/ PollRead \/ PollApply \/ Launch \/ Relaunch \/ Toggle \/ SelectDevice \/ PauseMic \/ Restart \/ RetryOK \/ RetryNoop

\* The 2 s timer keeps firing, launch finishes, and a retry that keeps being tried eventually works.
Spec == Init /\ [][Next]_vars /\ WF_vars(PollRead) /\ WF_vars(PollApply) /\ WF_vars(Launch) /\ SF_vars(RetryOK) /\ WF_vars(RetryNoop)

\* MP-F1: once the app has acted on the call, the mic stays closed unless the user resumed during it.
MicOffInCall == (inCall /\ seen /\ meet # "overridden") => ~running
\* MP-F1, the hold itself: while held, no restart path has reopened the mic.
HeldMeansOff == meet = "blocked" => ~running
\* MP-F2: after the user pauses, nothing (call end included) reopens the mic.
ManualPauseKept == ~userOn => ~running
\* The user's resume during a call holds until that call ends (decided 2026-10-29).
ResumeKept == resumed => meet = "overridden"
\* The mic stays closed while the pauseMicrophoneName mic is plugged in.
PauseMicOff == mic => ~running
\* MP-F3: a hold whose call has ended turns back into listening, unless another call started,
\* the user paused, the pause mic is plugged in, or an alert told the user that start() failed.
HeldResumes == (meet = "blocked" /\ ~inCall) ~> (running \/ inCall \/ ~userOn \/ mic \/ alerted)
====
