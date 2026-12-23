# Sticky paste

## Sub-features

- The remembered field gets the replaced text.
- The Return is decided on the spoken text, so a rule that inserts 「 does not cancel it.
- When the field cannot take the text, the clipboard gets the replaced text.

## How to get to it (user POV)

Set `macOS.stickyTarget` and `macOS.stickyWakeWords`. Put the cursor in a field, say the sticky wake word and then the text. Apps in `macOS.stickyEnterApps` also get a Return.

## Driving it with verify.py

`$V drive sticky`. Expected document: the replaced text followed by one newline, which is the Return.

## Gotchas

- The tmux pane target and the clipboard fallback are not driven here. [verify-sticky-mode](../../verify-sticky-mode/SKILL.md) models where a sticky paste may go.
