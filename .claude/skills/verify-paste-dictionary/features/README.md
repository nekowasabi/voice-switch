# Paste dictionary map

| Feature | File | Cases | Opens Superwhisper |
|---|---|---|---|
| Wake word, then the text is pasted into the app in front | [paste.md](paste.md) | `paste` | yes |
| Sticky wake word, then the text goes to the remembered field | [sticky.md](sticky.md) | `sticky` | yes |
| Superwhisper cannot take the recording, so the local recognizer's text is pasted | [local-fallback.md](local-fallback.md) | `paste-local`, `sticky-local` | no |

A change to the rules themselves needs `tests/macos/PasteReplacement/run.sh` (`replaceForPaste`) or `tests/macos/SpokenStop/run.sh` (`withoutSpokenStop`), and one case. A change to a delivery function needs every case.

Kept on the spoken text on purpose: wake actions, pane routing, triage, history and its copy button. No case here drives them.
