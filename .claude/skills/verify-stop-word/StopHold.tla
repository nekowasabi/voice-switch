---- MODULE StopHold ----
EXTENDS Naturals, Sequences
\* The undoable stop of one recording (StopHold and PasteTicket in MacDictationSession.swift). Time is abstract: a
\* listening or a transcription may end at any step after it began. The recognizer may miss the stop word once.
CONSTANT Fault
VARIABLES audio,     \* what was recorded: "word", "noise", "stop", or "echo" = a stop word a video said
          said,      \* how many of them the user said before the paste
          covered,   \* how many the last finished listening covered
          listening, \* how many the running listening covers, 0 = none runs
          missed,    \* the recognizer already missed once
          stop,      \* 0 = recording, else which piece is the stop word
          sent,      \* how many went to the transcription of the current stop
          old,       \* the same for a stop that was taken back while its transcription still runs, 0 = none
          confirmed, \* words after the current stop were confirmed, yet it was not taken back
          undone,    \* some stop was taken back
          pasted     \* how many are in the pasted text, 0 = nothing pasted yet
vars == <<audio, said, covered, listening, missed, stop, sent, old, confirmed, undone, pasted>>

\* The recognizer cannot tell whose stop word it is, and may drop a word it already covers behind it.
LastStop(n) == IF \E i \in 1..n : audio[i] \in {"stop", "echo"}
               THEN CHOOSE i \in 1..n : audio[i] \in {"stop", "echo"} /\ \A j \in (i + 1)..n : audio[j] \notin {"stop", "echo"}
               ELSE 0
Taken(n) == LastStop(n) > 0 /\ (audio[LastStop(n)] = "stop" \/ Fault = "anyvoice")
EndsWithStop(n) == \E i \in 1..n : audio[i] = "stop" /\ \A j \in (i + 1)..n : audio[j] = "noise"
Init == /\ audio = <<"word">> /\ said = 1 /\ covered = 0 /\ listening = 0 /\ missed = FALSE /\ stop = 0
        /\ sent = 0 /\ old = 0 /\ confirmed = FALSE /\ undone = FALSE /\ pasted = 0

Say == /\ pasted = 0 /\ said < 5 /\ said' = said + 1
       /\ \E piece \in {"word", "noise", "stop", "echo"} :
            audio' = IF Fault = "lose" /\ stop > 0 THEN audio ELSE Append(audio, piece)
       /\ UNCHANGED <<covered, listening, missed, stop, sent, old, confirmed, undone, pasted>>
\* While recording, a pause is listened to again and again. After a stop only new sound is.
Listen == /\ pasted = 0 /\ listening = 0
          /\ covered < Len(audio) \/ (stop = 0 /\ Fault # "once")
          /\ listening' = Len(audio)
          /\ UNCHANGED <<audio, said, covered, missed, stop, sent, old, confirmed, undone, pasted>>
HearStop == /\ pasted = 0 /\ stop = 0 /\ listening > 0
            /\ listening' = 0
            /\ \/ /\ Taken(listening) /\ stop' = LastStop(listening) /\ UNCHANGED missed
                  /\ covered' = (IF Fault = "behind" THEN listening ELSE stop')
                  /\ sent' = (IF Fault = "drop" /\ old > 0 THEN 0 ELSE Len(audio))
               \/ /\ ~EndsWithStop(listening) \/ ~missed
                  /\ covered' = listening
                  /\ missed' = (missed \/ EndsWithStop(listening)) /\ UNCHANGED <<stop, sent>>
            /\ UNCHANGED <<audio, said, old, confirmed, undone, pasted>>
HearWords == /\ pasted = 0 /\ stop > 0 /\ listening > 0
             /\ covered' = listening /\ listening' = 0
             /\ LET words == \E i \in (stop + 1)..listening : audio[i] = "word" \/ Fault = "loud"
                IN IF words /\ Fault # "late"
                   THEN stop' = 0 /\ old' = (IF old = 0 THEN sent ELSE old) /\ undone' = TRUE /\ UNCHANGED confirmed
                   ELSE confirmed' = (confirmed \/ words) /\ UNCHANGED <<stop, old, undone>>
             /\ UNCHANGED <<audio, said, missed, sent, pasted>>
\* A newer stop waits for the transcription of one that was taken back; that result is thrown away.
OldResult == /\ pasted = 0 /\ old > 0 /\ old' = 0 /\ pasted' = (IF Fault = "stale" THEN old ELSE 0)
             /\ UNCHANGED <<audio, said, covered, listening, missed, stop, sent, confirmed, undone>>
\* It may come before a running listening ends: the wait for that is bounded.
Result == /\ pasted = 0 /\ stop > 0 /\ old = 0 /\ sent > 0 /\ pasted' = sent
          /\ UNCHANGED <<audio, said, covered, listening, missed, stop, sent, old, confirmed, undone>>
Pasted == pasted > 0 /\ UNCHANGED vars
Next == Say \/ Listen \/ HearStop \/ HearWords \/ OldResult \/ Result \/ Pasted
Spec == Init /\ [][Next]_vars /\ WF_vars(Listen) /\ WF_vars(HearStop) /\ WF_vars(HearWords)
        /\ WF_vars(OldResult) /\ WF_vars(Result)

NoPasteAfterWords == pasted > 0 => ~confirmed
OnlyWordsUndo == undone => \E i, j \in 1..Len(audio) : i < j /\ audio[i] = "stop" /\ audio[j] = "word"
OnlyUserStops == stop > 0 => audio[stop] = "stop"
\* A word behind the stop word counts as unheard until a listening after the stop covers it.
Listened == stop > 0 /\ ~confirmed => \A i \in (stop + 1)..covered : audio[i] # "word"
Whole == Len(audio) = said /\ (pasted > 0 => pasted >= stop /\ stop > 0)
Stops == EndsWithStop(Len(audio)) ~> (pasted > 0 \/ ~EndsWithStop(Len(audio)))
====
