# 指定マイクでの起動

## Sub-features

入力の選択、構成変更後の待ち受け復帰、音声の受信。

## How to get to it (user POV)

USB マイクを接続し、メニューの「マイク」で選んでから起動し直す。設定の `microphones` でも指定できる。

## Driving it with verify.py

`"$V" baseline --mic "$MIC"` は設定ファイルの経路で入力を固定する。前後とも同じ入力名、`HAL detector=on gate=off`、再開後の `tap: buffer` が必要。メニュー選択の永続化は別途、通常版の再起動後に選択印とログで確認する。

## Gotchas

同名機器が複数ある場合や既定入力と同じで構成変更が起きない場合は判定できない。別の入力への自動切り替えを成功扱いしない。
