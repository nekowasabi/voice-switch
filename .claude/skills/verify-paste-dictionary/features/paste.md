# Wake dictation paste

## Sub-features

- The words in `dictation.transcriptReplacements` are replaced just before the paste.
- `trimBracketPunctuation`, `trimSymbolPunctuation` and `spokenSymbols` (all off by default) also shape that text: they drop the 、 and 。 of a pause around a symbol, and find a symbol's name by its reading.
- After a stop word the text ends before it, in the journal too. With a no-auto-paste `pasteMode` the audio keeps the stop word and `withoutSpokenStop` takes it off the text; a misheard one (ストック) stays visible.
- The journal row keeps the spoken text with `delivery` `paste`.

## How to get to it (user POV)

Set `dictation.pasteMode` to a Superwhisper mode with auto-paste off. Put the cursor in a text field, say the wake word and then the text, and stop talking.

## Driving it with verify.py

`$V drive paste`. Expected document: `翌日の「打合せの書類を作ってください。` for the spoken `明日の会議の資料を作ってください。`

## Gotchas

- With an auto-paste mode Superwhisper pastes before voice-switch sees the text, so the dictionary has no effect.
- An automatic recording ended by the stop word or the finish key uses the same function. No case drives that start, says a stop word, or turns on the three settings above. `verify-stop-word` replays do not cover the stop word here either: `finishStop` cuts the audio by time when `Replay.enabled`.
- WezTerm takes another branch of `pasteDictation` (a tmux buffer). Not driven here.
