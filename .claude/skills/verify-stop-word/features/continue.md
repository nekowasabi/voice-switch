# 本文の続きを残す

## Sub-features

停止語を引用する。途中で短く区切ってから続きを話す。

## How to get to it (user POV)

「音声入力」の後に「入力ストップという言葉を消して」と話す。「という」の前に短い間を置く場合も試す。

## Driving it with replay.py

[共通手順](../SKILL.md) の quoted、pause を確認。停止確定はゼロ。通常の無音終了が1回で、本文は引用も含めて全文一致する。210ms後の再開は StopDeadline と Swift の停止語試験で検査する。

## Gotchas

pause の指定は合成音声への120msの休止指示。実際の無音長を保証しない。誤停止がなくても本文が欠けた場合は S4 を不合格にする。
