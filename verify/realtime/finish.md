# トグルで確定

## Sub-features

R2。終了操作、冒頭補完、貼り付けと履歴。

## How to get to it (user POV)

最後まで話し、Superwhisper の録音トグルを押す。

## Driving it with verify.py

リポジトリ直下で `.claude/skills/verify-realtime/verify.py repeat` を実行する。証跡の各回のログ、画像、本文、journal.jsonl を一覧の基準で照合する。

## Gotchas

設定が異なるショートカットを送らない。ファイルを後から開いた場合は失敗。
