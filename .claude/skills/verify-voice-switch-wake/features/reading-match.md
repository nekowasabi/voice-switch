# Reading match

Reading match scores a frozen list of recognized phrases. Each phrase is labeled wake or no-wake. The scorer calls the production wake APIs twice: once with the configured kana readings, and once with no reading configured.

## Sub-features

- `configured-readings` wakes when the kana reading is the one in `corpus.json`.
- `surface-only` wakes when no reading is configured: `WakeWord.From` then uses the built-in table (`WakeReadingFallback`), or the surface word itself.
- `early-probe` asks `EarlyWake` and requires tail silence.
- `rejected-hypothesis` asks `RejectedWake` on an empty accepted text.
- `guard-rows` are phrases that must stay quiet.

## How to get to it (user POV)

- Run `verify.sh drive reading-match` after `verify.sh build`.
- There is no microphone control and no tray menu for this score.

## Driving it with verify-wake

Preconditions:

- `verify.sh doctor` prints `doctor: ok`.
- `corpus/corpus.json` is the file whose sha256 is `97fbaf6f615971d59eb0b509560c4939027d7b813a24f9eaf46765bacc8da593`.
- `VS_RUN_ID` is set when the evidence folder must be named.

- **Build.** Prepare the scorer. Run `verify.sh build`. Both build logs contain `0 Error(s)` and `wake-corpus.dll` exists under the scratch `build` directory.
- **Score.** Run `VS_RUN_ID=reading-match verify.sh drive reading-match`. Exit code 0. Stdout in the evidence folder contains `corpus_sha256=97fbaf6f615971d59eb0b509560c4939027d7b813a24f9eaf46765bacc8da593`, `rows=47`, `UNVERIFIED real-audio mac windows-hardware`, `floor configured hits>=15 misses<=8 false_wakes=0`, and `floor surface hits>=7 misses<=16 false_wakes=0`.
- **Totals.** The same stdout contains `rule=configured hits=<n> misses=<n> false_wakes=0 rejects=<n> rows=47` and the same shape for `rule=surface`. The only `miss` allowed is `houzei` (法政入力, distance 3), on both rules. The drive prints any other missed row and fails; a change may not add a `false_wake` either.
- **Rows.** Each phrase prints `row <rule> <id> expect=<wake|no-wake> got=<wake|no-wake> <hit|miss|false_wake|reject>`. Read the row lines for the phrase you changed. The totals alone do not say which phrase moved.

## Gotchas

- Hits are recognized-text matches, not heard wakes. Do not report a real-world recognition-rate change from this drive.
- The configured rule passes explicit readings into `WakeWord.From`. The surface rule does not. A matcher change and a lexicon change move different rows.
- Editing a label, or replacing `corpus.json`, changes the sha256 and fails the drive even if the totals still look calm.
- The printed floors (15 and 7 hits) are those of `plan/2026-10-29-wake/SPEC.md`, before the wake relaxations. They pass even when phrases that wake today are lost; the `miss` rows decide.
- `anzen` uses the dictionary reading `あんぜんにゅうりょく`. The string `あんぜいにゅうりょく` is already inside the shipped distance-2 gate and is not a guard.
