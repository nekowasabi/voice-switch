---- MODULE StopDeadline ----
EXTENDS Naturals
\* MacDictationSession.cut: long recordings and paths that may send.
\* t=0 is the acoustic end. Until speech resumes both inputs are identical.
CONSTANT Frames
VARIABLES t, resume, recognized, paintDelay, cut, painted
vars == <<t, resume, recognized, paintDelay, cut, painted>>
Never == 999
Init ==
    /\ t = 0 /\ resume \in {120, 210, Never}
    /\ recognized \in {30, 90, 120, 210} \* 210: detectDetailed recognizes again for alternatives
    /\ paintDelay \in {0, 10, 20}
    /\ cut = Never /\ painted = Never

Tick ==
    /\ t < 300 /\ t' = t + 10
    /\ UNCHANGED <<resume, recognized, paintDelay>>
    /\ cut' = IF cut = Never /\ t' < resume /\ t' >= recognized /\ t' >= Frames * 30
              THEN t' ELSE cut
    /\ painted' = IF painted = Never /\ t' >= cut' + paintDelay THEN t' ELSE painted

Next == Tick \/ (t = 300 /\ UNCHANGED vars)

NoFalseStop == resume # Never => cut = Never
Ordered == painted # Never => recognized <= cut /\ cut <= painted /\ painted <= t
Bounded == t = 300 /\ resume = Never => painted <= 300
Deadline == t = 100 /\ resume = Never => cut <= 100 /\ painted <= 100
====
