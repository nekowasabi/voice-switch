# 一度で終了する

## Sub-features

本文と停止語の間を空ける、続けて話す、本文なしで終了する。第一候補に停止語が無くても、認識の代替候補の末尾にあれば終了する。

## How to get to it (user POV)

「音声入力」で開始。「今日は晴れです」の後に「入力ストップ」と一度だけ言う。本文なしでは起動語の後に停止語だけを言う。

## Driving it with replay.py

[共通手順](../SKILL.md) の separate、inline、stop-alone を確認。語末から100ms以内に ended とその描画が揃う。本文ありは StandaloneStop が1回、本文は「今日は晴れです」。本文なしは引き渡しゼロ。

## Gotchas

代替候補での終了は実行ログに出ない（`stop check:` は `matched=heard` だけ）。`--stop-eval` の `source` で見分ける。合成音声の separate・inline・stop-alone はどれも第一候補で一致するので、代替候補での終了は未確認。

再生は停止語の音を切り落とす。実機で本文を自分で貼る設定（`pasteMode` の自動貼り付けが切）では、音を残して文字から停止語を消す（`SpokenStop.removed`）。この経路は `tests/macos/SpokenStop/run.sh` だけが検査する。

stopping は撤回できる。無音終了、上限終了、先走った確定、表示欠落も不合格。長文・送信可能な操作はモデルと実機で別途確認する。
