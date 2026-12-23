# Wake dictation paste

## Sub-features

- The words in `dictation.transcriptReplacements` are replaced just before the paste.
- The journal row keeps the spoken text with `delivery` `paste`.

## How to get to it (user POV)

Set `dictation.pasteMode` to a Superwhisper mode with auto-paste off. Put the cursor in a text field, say the wake word and then the text, and stop talking.

## Driving it with verify.py

`$V drive paste`. Expected document: `翌日の「打合せの書類を作ってください。` for the spoken `明日の会議の資料を作ってください。`

## Gotchas

- With an auto-paste mode Superwhisper pastes before voice-switch sees the text, so the dictionary has no effect.
- An automatic recording ended by the stop word or the finish key uses the same function. This case does not drive that start.
- WezTerm takes another branch of `pasteDictation` (a tmux buffer). Not driven here.
