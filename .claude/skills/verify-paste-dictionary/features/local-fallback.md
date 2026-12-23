# Paste from the local recognizer

## Sub-features

- When the handoff to Superwhisper is refused, Apple Speech transcribes the recording and the replaced text is pasted.
- The same holds for a sticky dictation.

## How to get to it (user POV)

Name a Superwhisper mode the handoff refuses: a language-model mode that is not in `preserveTranscriptModeNames`, or a mode that does not exist for a sticky dictation. Then dictate as usual.

## Driving it with verify.py

`$V drive paste-local sticky-local`. The log must have `superwhisper handoff: not dispatched`.

## Gotchas

- `paste-local` needs a mode with auto-paste off and a language model. A `pasteMode` that does not exist is ignored instead of refused, and Superwhisper's active mode takes the recording.
