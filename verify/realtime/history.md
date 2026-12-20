# 入力できないときの復元

## Sub-features

R4。無音終了の履歴。貼り付けを断ったときの履歴と失敗表示。

## How to get to it (user POV)

トグルを押さずに待つ（無音終了）。別の試行では、文字を打てない場所（ボタン）を前面にして Cmd+J で終える。

## Driving it with verify.py

リポジトリ直下で `.claude/skills/verify-realtime/verify.py history` を実行する（無音終了）。断られる場合は `VS_OPAQUE_TRIALS=blocked .claude/skills/verify-realtime/verify.py opaque` を実行する。証跡の各回のログ、画像、本文、journal.jsonl を一覧の基準で照合する。

## Gotchas

履歴の delivery が history であること。明示的に確定したのに入力できなければ成功表示は不可で、ログに `paste: refused <理由>` が残ること。日本語入力を選んでいるだけでは断らない（2026-12-20 に変更）。
