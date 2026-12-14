-------------------------- MODULE TargetDelivery --------------------------
EXTENDS Naturals, Sequences
CONSTANT Fault

\* VoiceTarget.swift: one TargetCommand, an admissible body and one replay while the ID is retained.
\* AX/CGEvent side effects describe the last checked observations, not atomic OS delivery.
Keys == {"enter", "commandEnter", "controlEnter"}
Commands == {<<"send", k>> : k \in Keys \cup {"none"}} \cup
            {<<v, "enter">> : v \in {"input", "negated", "withdrawn", "unclear"}} \cup {<<"input", "none">>}
\* Listener.submit: enrollment is optional. A configured check must positively match.
Allowed == {"verified", "notEnrolled"}
Requests == Allowed \cup {"automatic", "speakerRejected", "stale", "duplicate", "incomplete", "revised"}
Matches == {"missing", "unique", "duplicate", "replaced"}
Focus == {"here", "otherApp", "otherWindow", "otherField"}
\* Independent observations between lookup, write and readback. Stale covers cancellation or a new generation.
Screens == [app : Matches, window : Matches, field : Matches, focus : Focus,
            value : {"empty", "body", "other"}, state : {"ok", "secure", "readOnly", "stale"}]

VARIABLES phase, cmd, request, row, replayed, selected, writes, checked, posts
vars == <<phase, cmd, request, row, replayed, selected, writes, checked, posts>>
Inputs == <<cmd, request, row, replayed>>
Finished == {"refused", "saved", "draft", "posted", "ignored"}
Init == /\ phase = "heard" /\ cmd \in Commands /\ request \in Requests
        /\ row = IF request = "duplicate" THEN "existing" ELSE "empty"
        /\ replayed = FALSE /\ selected = <<>> /\ writes = <<>> /\ checked = <<>> /\ posts = <<>>

\* deliverVoiceTarget reserves .action via DictationHistory.add before touching the UI.
Admits == /\ request \notin {"automatic", "stale"}
          /\ (request # "speakerRejected" \/ Fault = "speaker")
          /\ (row = "empty" \/ (Fault = "retry" /\ row = "action"))
\* "unclear" includes a possible second address or a question. Both stay in history.
WantsInput == /\ request # "incomplete"
              /\ (request # "revised" \/ Fault = "revision")
              /\ (cmd[1] \in {"input", "negated"} \/ (cmd[1] = "send" /\ cmd[2] # "none")
                  \/ (cmd[1] = "unclear" /\ Fault = "guess"))
WantsSend == cmd[1] = "send" \/ (Fault = "negated" /\ cmd[1] = "negated")
Claim ==
    /\ phase = "heard"
    /\ phase' = IF ~Admits THEN "refused" ELSE IF WantsInput THEN "lookup" ELSE "saved"
    /\ row' = IF ~Admits THEN row ELSE IF Fault = "triage" THEN "history" ELSE "action"
    /\ UNCHANGED <<cmd, request, replayed, selected, writes, checked, posts>>

\* MacTargetUI.resolve and read: bundle ID, window title and field identifier. Two means two or more.
Lookup ==
    /\ phase = "lookup"
    /\ \E a, w, f \in 0..2, safeEmpty \in BOOLEAN :
        LET found == a = 1 /\ (w = 1 \/ (Fault = "window" /\ w > 1)) /\ f = 1 /\ safeEmpty
        IN /\ phase' = IF ~found THEN "saved" ELSE IF WantsSend THEN "activate" ELSE "write"
           /\ selected' = IF found THEN <<a,w,f>> ELSE <<>>
    /\ UNCHANGED Inputs /\ UNCHANGED <<writes, checked, posts>>

\* MacTargetUI.focus activates only for send; focus may move again.
Activate == /\ phase = "activate" /\ phase' = "write"
            /\ UNCHANGED Inputs /\ UNCHANGED <<selected, writes, checked, posts>>
MatchesField(s, text) ==
    /\ s.app = "unique" /\ s.window = "unique" /\ s.field = "unique" /\ s.state = "ok"
    /\ s.value = text /\ (~WantsSend \/ s.focus = "here")

\* AXValue can take effect despite an error. Count the attempt even when readback is skipped.
Write ==
    /\ phase = "write"
    /\ \E s \in Screens :
        LET ok == MatchesField(s, "empty")
            text == IF Fault = "raw" THEN "utterance" ELSE "body"
        IN /\ writes' = IF ok THEN Append(writes, <<text,s>>) ELSE writes
           /\ phase' \in IF ok THEN {"readback", "saved"} ELSE {"saved"}
    /\ UNCHANGED Inputs /\ UNCHANGED <<selected, checked, posts>>

\* matches(command.body) resolves the same target again and reads the actual value.
Readback ==
    /\ phase = "readback"
    /\ \E s \in Screens :
        LET ok == MatchesField(s, "body")
        IN /\ checked' = IF ok /\ WantsSend THEN s ELSE <<>>
           /\ phase' = IF ~ok THEN "saved" ELSE IF WantsSend THEN "confirm" ELSE "draft"
    /\ UNCHANGED Inputs /\ UNCHANGED <<selected, writes, posts>>

\* MacTargetUI.press checks focus again before posting a PID-directed key pair without a receipt.
Post ==
    /\ phase = "confirm"
    /\ \E focus \in Focus \cup {"secure"} :
        LET ok == focus = "here" \/ (Fault = "focus" /\ focus = "otherField")
        IN /\ posts' = IF ok THEN Append(posts, <<cmd[2],focus>>) ELSE posts
           /\ phase' = IF ok THEN "posted" ELSE "draft"
    /\ UNCHANGED Inputs /\ UNCHANGED <<selected, writes, checked>>

\* Activation, AX or key creation can fail. No second route takes over.
Fail == /\ phase \in {"activate", "write", "confirm"}
        /\ phase' = IF phase = "confirm" THEN "draft" ELSE "saved"
        /\ UNCHANGED Inputs /\ UNCHANGED <<selected, writes, checked, posts>>

\* Repeated completion before or after an effect, including uncertain key delivery.
Retry == /\ row = "action" /\ ~replayed /\ replayed' = TRUE
         /\ phase' = IF Fault = "resend" /\ phase = "posted" THEN "confirm"
                     ELSE IF Admits /\ WantsInput THEN "lookup"
                     ELSE IF phase = "posted" THEN "ignored" ELSE phase
         /\ UNCHANGED <<cmd, request, row, selected, writes, checked, posts>>
Done == phase \in Finished /\ UNCHANGED vars
Next == Claim \/ Lookup \/ Activate \/ Write \/ Readback \/ Post \/ Fail \/ Retry \/ Done
Spec == Init /\ [][Next]_vars

TypeOK ==
    /\ phase \in Finished \cup {"heard", "lookup", "activate", "write", "readback", "confirm"}
    /\ cmd \in Commands /\ request \in Requests /\ row \in {"empty", "existing", "action", "history"}
    /\ replayed \in BOOLEAN /\ (selected = <<>> \/ selected \in (0..2) \X (0..2) \X (0..2))
    /\ checked \in Screens \cup {<<>>}
    /\ \A i \in DOMAIN writes : writes[i][1] \in {"body", "utterance"} /\ writes[i][2] \in Screens
    /\ \A i \in DOMAIN posts : posts[i][1] \in Keys /\ posts[i][2] \in Focus
Recoverable == phase \notin {"heard", "refused"} => row \in {"action", "history"}
\* DictationHistoryEntry.eligibleForTriage includes .history even on failure.
NoOtherRoute == row # "history"
UniqueSelection == selected = <<>> \/ selected = <<1,1,1>>
AtMostOnce == Len(writes) <= 1 /\ Len(posts) <= 1
Expected(f, v) == [app |-> "unique", window |-> "unique", field |-> "unique",
                   focus |-> f, value |-> v, state |-> "ok"]
CorrectInput ==
    \A i \in DOMAIN writes :
        /\ request \in Allowed /\ row = "action" /\ selected = <<1,1,1>> /\ cmd[1] \in {"send", "input", "negated"}
        /\ (cmd[1] = "send" => cmd[2] \in Keys) /\ writes[i][1] = "body"
        /\ writes[i][2] = Expected(IF cmd[1] = "send" THEN "here" ELSE writes[i][2].focus, "empty")
CorrectKey ==
    \A i \in DOMAIN posts :
        /\ request \in Allowed /\ Len(writes) = 1 /\ cmd[1] = "send" /\ checked = Expected("here", "body")
        /\ posts[i] = <<cmd[2], "here">>
==========================================================================
