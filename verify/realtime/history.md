# 入力できないときの復元

## Sub-features

R4。入力拒否時の履歴と失敗表示、無音終了の履歴。

## How to get to it (user POV)

日本語入力ソースを選択してトグルで終了する。別の試行ではトグルを押さずに待つ。

## Driving it with verify.py

リポジトリ直下で `VS_TEST_IME=com.justsystems.inputmethod.atok36.Japanese .claude/skills/verify-realtime/verify.py history` を実行する。証跡の各回のログ、画像、本文、journal.jsonl を一覧の基準で照合する。

## Gotchas

履歴の delivery が history であること。明示的に確定したのに入力できなければ成功表示は不可。
