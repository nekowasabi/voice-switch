--------------------------- MODULE ProposalCounts ---------------------------
EXTENDS Naturals, Sequences, FiniteSets

\* The CLI test's append order. A has no label. F starts partway through a run.
Rows == <<<<"A","pending">>, <<"A","executing">>, <<"A","done">>,
          <<"B","review">>, <<"B","dismissed">>, <<"C","pending">>,
          <<"C","pending">>, <<"C","review">>, <<"C","review">>, <<"C","done">>,
          <<"D","listed">>, <<"E","hidden">>, <<"F","done">>, <<"F","review">>>>
IDs == {"A", "B", "C", "D", "E", "F"}
Initial == {"pending", "review", "listed", "hidden"}
VARIABLES n, first, held
vars == <<n, first, held>>
Init == /\ n = 0 /\ first = [i \in IDs |-> "none"] /\ held = {}

Read ==
    /\ n < Len(Rows)
    /\ LET id == Rows[n+1][1]
           stage == Rows[n+1][2]
           category == IF stage \in Initial THEN stage ELSE "unknown"
       IN /\ first' = IF first[id] = "none"
                     THEN [first EXCEPT ![id] = category] ELSE first
          /\ held' = IF first[id] = "pending" /\ stage = "review"
                     THEN held \cup {id} ELSE held
    /\ n' = n + 1
Done == n = Len(Rows) /\ UNCHANGED vars
Next == Read \/ Done
Spec == Init /\ [][Next]_vars

\* A and C stay in the denominator even after completion or a later hold.
Count(stage) == Cardinality({i \in IDs : first[i] = stage})
FirstDecision ==
    /\ Count("pending") = IF n < 1 THEN 0 ELSE IF n < 6 THEN 1 ELSE 2
    /\ Count("review") = IF n < 4 THEN 0 ELSE 1
    /\ Count("unknown") = IF n < 13 THEN 0 ELSE 1
    /\ held = IF n < 8 THEN {} ELSE {"C"}
=============================================================================
