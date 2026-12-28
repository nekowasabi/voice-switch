---- MODULE WatchOnce ----
\* The way back to a mic marked for sending only zeros, when an input fails to open. MicLive.tla assumes that a
\* plugged-in input always opens and that a watcher keeps hearing; in the code each watcher reports sound once.
\* Each action is one main-thread step of Listener in MacApp.swift, except Hear (the watcher's IOProc).
CONSTANT Repaired \* FALSE = the code. TRUE = checkSilence leaves heardAgain alone while no input runs (a proposal).
VARIABLES
    running, \* Listener.running
    sends,   \* world: the marked mic sends real samples
    marked,  \* the mic is in Listener.silent
    watch,   \* its zero watcher: "none", "armed", or "spent" once it has reported
    heard    \* the mic is in Listener.heardAgain
vars == <<running, sends, marked, watch, heard>>

Init == running = TRUE /\ sends = FALSE /\ marked = FALSE /\ watch = "none" /\ heard = FALSE

\* attemptStart(): start() ends with watchSilent(), which keeps an open watcher. When start() throws, nothing touches it.
Start(m) == \/ running' = TRUE /\ watch' = IF ~m THEN "none" ELSE IF watch = "none" THEN "armed" ELSE watch
            \/ running' = FALSE /\ watch' = watch

Toggle == sends' = ~sends /\ UNCHANGED <<running, marked, watch, heard>>
Mark == running /\ ~marked /\ ~sends /\ marked' = TRUE /\ Start(TRUE) /\ UNCHANGED <<sends, heard>>
\* A device notice, a configuration change or a stall while running, else the 10 s retry.
Reopen == Start(marked) /\ UNCHANGED <<sends, marked, heard>>
\* reroute() while no input runs: watchSilent() then closes every watcher, and the next start opens a fresh one.
Notice == ~running /\ watch' = "none" /\ UNCHANGED <<running, sends, marked, heard>>
Hear == watch = "armed" /\ sends /\ watch' = "spent" /\ heard' = TRUE /\ UNCHANGED <<running, sends, marked>>
\* checkSilence empties heardAgain, then revive() returns early unless an input runs.
Timer == /\ heard /\ (Repaired => running) /\ heard' = FALSE /\ UNCHANGED sends
         /\ IF running /\ marked THEN marked' = FALSE /\ Start(FALSE) ELSE UNCHANGED <<running, marked, watch>>

Next == Toggle \/ Mark \/ Reopen \/ Notice \/ Hear \/ Timer
Spec == Init /\ [][Next]_vars

\* While listening, a marked mic can still be heard: its watcher has not reported yet, or its report is waiting.
WayBack == running /\ marked => watch = "armed" \/ heard
====
