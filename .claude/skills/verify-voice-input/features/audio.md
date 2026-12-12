# 小声と周囲の音

## Sub-features

起動語だけ、本文付き、似た非起動語、停止語、雑音だけを区別する。

## How to get to it (user POV)

「音声入力、明日の予定を教えて」と小声で話し、「入力ストップ」で終える。

## Driving it with --check

`full` の [audio.py](../audio.py) が Kyoko の速度と高さを変え、同じ WAV を既定設定と `whisperMode: true` で一度ずつ通す。小声の各水準で起動語、本文の「明日」と「予定」、停止語の検出数がそれぞれ増えること。通常音量と騒音下では減らないこと。非起動語や雑音で起動しないこと。

## Gotchas

起点では `whisperMode` が未定義のため有効側は設定エラーになる。`audio/off.err` の `voiced=` と `apple=` を判定行と照合する。第2認識器は切り離し、`whisper=<unavailable>` を確認する。合成音の減衰は実際のささやきやマイク特性を再現しない。停止語は文字認識までで、録音終了操作は含まない。
