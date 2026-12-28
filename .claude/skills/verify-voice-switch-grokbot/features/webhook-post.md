# Webhook delivery

An action with `tokenEnv` POSTs the dictation to its `https://` URL as multipart form fields, with a bearer token read from that environment variable. It opens no URL. The README's "Webhook delivery" section shows the Grok Bot setup.

## Sub-features

- `WH1` without `fields`, the Pebble Index shape is sent: `transcription`, `recordedAt` (Unix ms), `client`=`ring`.
- `WH2` in `fields`, `{text}` and `{recordedAtMs}` are filled in; the same words spoken inside the dictation stay as spoken.
- `WH3` `tokenEnv` without an `https://` URL, or with an empty name, is rejected when the config loads.
- `WH4` the handoff posts the text and does not launch a URL.

## How to get to it (user POV)

- Copy the `grokbot-webhook` action from `config.example.grokbot.json`, set its URL, and set the environment variable.
- Speak `ボットに送信`, then the message.

## Driving it with verify.sh

- Run `VS_RUN_ID=<name> $V drive webhook-post`.
- **Proof.** `exit=0`, three `PASS` lines (`WH1`-`WH4` on Windows), and `MATCH mac` twice (`WH1` and `WH2` in Swift). `mac.txt` holds the last field list.

## Gotchas

- The Windows handoff test replaces the sender. The multipart body, the `Authorization` header and a real receiver are not driven on either platform.
- Swift's rejection of a bad `tokenEnv` is covered by `tests/url-actions/run.py`, not here.
- Never commit a token or a real Worker URL.
