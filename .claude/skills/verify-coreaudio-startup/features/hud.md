# 起動直後の録音表示

## Sub-features

Superwhisper の直接録音中に録音表示が出て、終了後に処理中の表示へ移る。

## How to get to it (user POV)

通常版の起動直後に Superwhisper 自身の録音キーを押す。Voice Switch の起動語とは経路が異なる。

## Driving it with macOS log

検証版の終了後、利用者が通常版で行った録音を観察する。新しい録音や貼り付けを勝手に開始しない。

```sh
pid=$(pgrep -x superwhisper | while read -r p; do
  case "$(ps -p "$p" -o comm=)" in */superwhisper.app/Contents/MacOS/superwhisper) echo "$p";; esac
done)
test -n "$pid" && /usr/bin/log show --last 5m --style compact --predicate "process == 'coreaudiod' AND eventMessage CONTAINS 'Report client $pid running:'"
tail -2000 ~/Library/Logs/voice-switch.log | grep -E 'superwhisper direct:|hud:|audio configuration changed|Z paused$'
```

同じ録音の `running: yes`、`superwhisper direct: recording`、`hud: recording`、`running: no`、`hud: processing` を照合する。現地時刻と UTC を揃え、録音開始から表示要求までの差を残す。画面表示を証明する場合は録音開始操作と HUD の両方を目視または画面収録で確認する。

## Gotchas

該当する録音や一意な PID がない場合は未検証。ログだけでは実際の描画を証明できない。通常版での観察は自動試験の対象外。
