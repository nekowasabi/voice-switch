# エコー除去を有効にした待ち受け

## Sub-features

再生音の取得開始とマイクの発話検出を併用し、再構成後も入力を受け取る。

## How to get to it (user POV)

設定の `dictation.echoCancellation` を有効にして起動する。省略時も有効。

## Driving it with verify.py

修正前は `"$V" reproduce --mic "$MIC"`、修正後は `"$V" check --mic "$MIC"`。両設定の差が `echoCancellation` だけで、両方で `HAL detector=on`、有効時だけ `playback tap: on` と `gate=on` が出ることを確認する。修正後は両方で入力が復帰し、長時間停止もエラー60もないこと。

## Gotchas

再生音の取得自体が失敗した場合は比較不能。取得を無効化しただけでは修正を証明できない。スピーカー音を除去できたかどうかは別の試験。
