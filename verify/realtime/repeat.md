# 連続入力

## Sub-features

R3。前回の録音が次の発話を塞がない。

## How to get to it (user POV)

入力が終わったら新しい書類で同じ操作を繰り返す。

## Driving it with verify.py

リポジトリ直下で `.claude/skills/verify-realtime/verify.py repeat` を実行する。証跡の各回のログ、画像、本文、journal.jsonl を一覧の基準で照合する。

## Gotchas

途中で再起動しない。3件の録音 ID と本文を照合する。
