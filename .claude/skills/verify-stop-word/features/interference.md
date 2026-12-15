# 雑音とクリック音があっても停止する

## Sub-features

小さい定常音が続く口述と、停止語の直後に短い音が入る自動録音を試す。

## How to get to it (user POV)

「音声入力」で録音を始めるか、自動録音中に本文を話す。「入力ストップ」と一度言い、入力先に命令が残らないことを確認する。

## Driving it with replay.py

[共通手順](../SKILL.md) のビルドと事前確認の後に実行する。

```sh
E=$(mktemp -d .build/stop-noise.XXXXXX)
echo "$E"
python3 -B tests/voice-control/replay.py --audio-dir "$E/audio" \
  --case fan-stop --case auto-click-stop --case auto-room-stop > "$E/noise.jsonl"
python3 -B tests/voice-control/score.py "$E/noise.jsonl" > "$E/score.json"
```

fan-stop は語末から2秒間の雑音が消える前に終了すること。auto-click-stop は語末の90ms後に4msの音を挿入する。auto-room-stop は「ストップ」の後に音量が30msごとに変わる環境音を2秒間流す。入力は実機と同じ100ms単位。候補を表示したら録音表示に戻らず、環境音が続いている間に終了すること。

いずれも cuts が StandaloneStop の1件だけで、stop 行の correct が真、body が expected_body に一致すること。draw_ms から anchor_ms を引き、100msの期限も独立に判定する。

## Gotchas

自動録音はローカルの Whisper モデルが必要。計測用の一時ホームにリンクを作れない場合は試験不成立。採点の終了値だけで合格にしない。再生では実際の貼り付けと物理画面を確認できない。
