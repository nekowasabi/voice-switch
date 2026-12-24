# 本文の続きを残す

## Sub-features

停止語を引用する。途中で短く区切ってから続きを話す。`dictation.stopHold` が有効なら、停止した後でも貼り付けの前に続きを話せば録音に戻る。

## How to get to it (user POV)

「音声入力」の後に「入力ストップという言葉を消して」と話す。「という」の前に短い間を置く場合も試す。

## Driving it with replay.py

[共通手順](../SKILL.md) の quoted、pause を確認。停止確定はゼロ。通常の無音終了が1回で、本文は引用も含めて全文一致する。210ms後の再開は StopDeadline と Swift の停止語試験で検査する。

`stopHold` の停止は、`python3 docs/experiments/stop-word/replay_synthetic.py --rep 3` の hold で見る。cut off が0なら、続きのある例で貼り付けていない。模擬の文字起こしが返るまでの時間は `--result-ms`。判定の全順序は `tests/macos/StopHold`、設計は `StopHold.tla`。

## Gotchas

再生は `submit` の手前で終わる。2回目の停止が前の引き渡しを待つこと、捨てた結果を貼らないことは、実機で `dictation taken back` のログと貼り付け先を見て確かめる。

「stop, 700 ms, more」は、模擬の結果が 900ms で返ると途中で貼り付く。続きの確認が、貼り付け前の待ち（最大 0.3 秒）に間に合わないため。`--result-ms 1200` なら録音に戻る。

pause の指定は合成音声への120msの休止指示。実際の無音長を保証しない。誤停止がなくても本文が欠けた場合は S4 を不合格にする。
