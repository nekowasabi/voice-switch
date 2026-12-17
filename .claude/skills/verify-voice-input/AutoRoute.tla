--------------------------- MODULE AutoRoute ---------------------------
EXTENDS Integers

\* Percentages of wants_action, self_task, write_text: the cases of routes.py, and one clear non-request.
Samples == {<<95,95,5>>, <<95,85,85>>, <<95,72,69>>, <<95,80,93>>,
            <<95,60,40>>, <<95,20,20>>, <<50,95,5>>, <<5,95,5>>}
VARIABLES scores, stage
vars == <<scores, stage>>
Intent == scores[1]
Task == scores[2]
Draft == scores[3]

\* TriageClassifier.decide, resolveDominantKind, resolveBestKindWhenUnjudged.
\* Only self_task is configured. All other kinds score 5.
Dominates == Task >= 85 /\ Task - Draft >= 15
Chosen ==
    IF Task >= 70 /\ Draft >= 70
    THEN Dominates \/ (Task >= 80 /\ Task > Draft)
    ELSE IF Task >= 70 THEN TRUE
         ELSE IF Draft >= 70 THEN FALSE
         ELSE Task >= 55 /\ Draft <= 30 /\ Task - Draft >= 30

\* TriageClassifier.hasCompetingUnsureAnswer for a light route.
Competing == ~Dominates /\ Draft > 30 /\ (Draft >= 50 \/ Task - Draft < 25)

Init == scores \in Samples /\ stage = "said"

\* TriageService.classify checks competition before selecting a destination.
Classify ==
    /\ stage = "said"
    /\ stage' = IF Intent <= 30 THEN "listed"
                ELSE IF Intent >= 70 /\ Chosen /\ ~Competing THEN "pending" ELSE "review"
    /\ UNCHANGED scores
Expire ==
    /\ stage = "pending"
    /\ stage' = "approved"
    /\ UNCHANGED scores
Start ==
    /\ stage = "approved"
    /\ stage' = "executing"
    /\ UNCHANGED scores
Run ==
    /\ stage = "executing"
    /\ stage' = "ran"
    /\ UNCHANGED scores
Done == stage \in {"review", "listed", "ran"} /\ UNCHANGED vars
Next == Classify \/ Expire \/ Start \/ Run \/ Done
Spec == Init /\ [][Next]_vars
OnlyClearTask == stage = "ran" => (Intent >= 70 /\ Task >= 70 /\ Draft <= 30)
UnsureIntentAsks == stage = "listed" => Intent <= 30
=========================================================================
