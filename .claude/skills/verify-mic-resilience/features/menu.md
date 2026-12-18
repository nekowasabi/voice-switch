# メニューの応答と手動選択

## Sub-features

使用中の入力を確認する。接続済みの別マイクを手動選択する。

## How to get to it (user POV)

メニューバーのVoiceSwitchアイコンから「マイク」を開く。「使用中」とチェックの付いた優先マイクは異なる場合がある。

## Driving it with verify

`"$V" menu` で実際のサブメニューを開く。使用中の名前が最新の待ち受けログと一致し、その機器と「システムのデフォルト」が選択可能なら表示試験に合格。

手動変更は専用環境でのみ、RXが選択済みの状態で実行する。

```sh
VS_RUN_ID="manual-$(date +%s)" .claude/skills/verify-voice-switch-mac/mic-switch.sh 'MacBook Proのマイク'
"$V" menu
```

results.txt の切替後の最後の listening on が指定名で、復元後の表示と優先設定が元通りかを照合する。予備入力中にも実施し、復元後の優先マイクはチェックで確認する。

## Gotchas

microphones が空でない設定は表示専用。既存スクリプトは再開と選択変更を行うため、普段の環境で実行しない。別の機器で待ち受けてもスクリプト単体では成功する場合がある。
