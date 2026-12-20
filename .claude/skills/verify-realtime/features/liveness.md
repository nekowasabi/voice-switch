# 次の発話: どの結果のあとでも動き続けること

## Sub-features

| 項目 | 合格条件 | 状態（2026-12-20） |
|---|---|---|
| L1 | 成功、失敗、保存、Esc、「recording replaced」のどのあとでも、次に話すとオートウェイクが開く | 未検証。Esc のあと HUD が出なくなる不具合は直したが、項目としては走らせていない |
| L2 | 声を 1 秒以上出したのに開かなかったとき、ログの理由が実際の理由と合っている | 不合格。07:50 台に 18.6 秒の発話が「shorter than minSpeechMs」と記録された。実際は声の判定（Silero）が声と認めなかった場合もこの文言になる |
| L3 | 録音が始まると 0.5 秒以内に HUD が出て、確定から 1 秒以内に Superwhisper の窓が出る | 自動録音は合格（窓 0.15〜0.22 秒）。Cmd+J から HUD は中央値 0.78 秒で不合格 |
| L4 | 録音のあと、Superwhisper に終わっていない録音が残らない | 未検証 |

## How to get to it (user POV)

一度話して結果を見たあと、何も操作せずにもう一度話す。HUD が灰色（聞き取り中）から青（録音中）に変われば開いている。

## Driving it with timeline.py

```sh
python3 .claude/skills/verify-realtime/timeline.py --since 2026-12-20T07:00
```

発話ごとに、HUD、確定、Superwhisper のマイクと窓、終わり方、直接録音にならなかった理由を一行で出す。L1 は、失敗や取り消しの行の次の行が開いているかで読む。`verify.py repeat` は成功のあとの 3 連続だけを確かめる。

## Gotchas

- 入力の直後（キーやマウスの操作から数秒）は、オートウェイクを開かない決まりがある。開かない理由を調べるときは `inputIdleSeconds` も見る。
- 再生中の音は声として数えない（「speaker playback is not a voice」）。合成音声の検証で試験設定だけエコー抑制を切るのはこのため。
