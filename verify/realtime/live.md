# 発話中の変換

## Sub-features

R1。自動開始、録音画面、途中の文字。

## How to get to it (user POV)

キーを押さずに台本を読む。端末内の音声と単語の確認後に専用モードの録音ウィンドウが現れる。

## Driving it with verify.py

リポジトリ直下で `.claude/skills/verify-realtime/verify.py repeat` を実行する。証跡の各回のログ、画像、本文、journal.jsonl を一覧の基準で照合する。

## Gotchas

録音中の画像で本文を目視し、同じ sid で終了操作前のマイク使用を確認する。波形や realtimeEnabled だけでは途中の変換を証明できない。
