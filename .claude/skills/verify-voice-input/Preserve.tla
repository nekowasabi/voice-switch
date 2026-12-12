------------------------------ MODULE Preserve ------------------------------
EXTENDS Naturals, Sequences

\* A token is an unchanged character or one whole approved dictionary entry.
\* The third field says whether using the polished output is safe.
Cases == { << <<"alias", "5", "%">>, <<"term", "5", "%">>, TRUE >>,
           << <<"alias", "alias">>, <<"term", "term">>, TRUE >>,
           << <<"alias", "no">>, <<"term">>, FALSE >>,
           << <<"first", "alias">>, <<"term">>, FALSE >>,
           << <<"alias">>, <<"term", "send">>, FALSE >>,
           << <<"alias", "5">>, <<"term", "6">>, FALSE >>,
           << <<"alias", "%">>, <<"term">>, FALSE >>,
           << <<"alias", " ", "a">>, <<"term", "a">>, FALSE >>,
           << <<"alias">>, <<"second">>, FALSE >> }

VARIABLES pair, cursor, stage
vars == <<pair, cursor, stage>>
Source == pair[1]
Output == pair[2]
EndSource == cursor > Len(Source)
EndOutput == cursor > Len(Output)
CanConsume ==
    IF EndSource \/ EndOutput THEN FALSE
    ELSE LET x == Source[cursor]
             y == Output[cursor]
         IN x = y \/ <<x, y>> \in {<<"alias", "term">>, <<"term", "second">>}

Init == /\ pair \in Cases /\ cursor = 1 /\ stage = "comparing"
Consume ==
    /\ stage = "comparing" /\ CanConsume
    /\ cursor' = cursor + 1
    /\ UNCHANGED <<pair, stage>>
Decide ==
    /\ stage = "comparing" /\ ~CanConsume
    /\ stage' = IF EndSource /\ EndOutput THEN "polished" ELSE "original"
    /\ UNCHANGED <<pair, cursor>>
Done == stage # "comparing" /\ UNCHANGED vars
Next == Consume \/ Decide \/ Done
Spec == Init /\ [][Next]_vars
WholeTranscript == stage = "comparing" \/ ((stage = "polished") = pair[3])
=============================================================================
