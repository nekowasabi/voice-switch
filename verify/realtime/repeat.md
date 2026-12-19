# 連続入力

## Sub-features

R3。前回の録音が次の発話を塞がない。

## How to get to it (user POV)

入力が終わったら新しい書類で同じ操作を繰り返す。

## Driving it with verify.py

リポジトリ直下で `.claude/skills/verify-realtime/verify.py repeat` を実行する。証跡の各回のログ、画像、本文、journal.jsonl を一覧の基準で照合する。

## Gotchas

途中で再起動しない。各回のログで新しい VoiceSwitch の sid と Superwhisper の録音フォルダ ID を関連付ける。各 ID が3回とも異なり、ジャーナルに各 sid の新規行が一件ずつあることを確認する。
