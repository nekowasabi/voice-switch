---
name: verify-wake-merge
description: macOS版voice-switchのウェイクワード検出とSuperwhisperとの本文マージを日本語合成音声で評価する。冒頭欠落、二重入力、誤起動の比較検証に使う。
---

# 音声入力の開始と本文の復元

[検証一覧](features/README.md)で対象を選ぶ。リポジトリ直下の同じシェルで実施。
対象は「音声入力」で始める経路。呼びかけ不要の noWakeWord と Windows 版は対象外。

## Launch

macOS でリポジトリ直下から実行する。Swift と日本語の合成音声 Kyoko、Apple Speech の日本語モデルが必要。

```sh
sh .claude/skills/verify-wake-merge/verify.sh
```

リリースビルド後、音声区間検出の自己診断、マージ、録音の識別・取消、合成音声の順に検証する。
各試行は専用の一時フォルダを使う。認識処理を共有するため同時実行しない。

## Doctor

```sh
say -v '?' | grep '^Kyoko '
.build/release/voice-switch --vad-selftest
```

Kyoko がなければシステム設定で追加する。失敗時は冒頭の `Evidence` に表示されたフォルダの
`build.log` と `doctor.log` を確認する。検証用バイナリはインストールしない。

## Drive

[W0・W1](features/wake.md) はコマンド実行をマーカーで確認する。W2〜W7 は
`--simulate … replay` で Apple Speech と実際の待機・録音判定を通す。
[M1〜M10](features/merge.md) は表の入力を固定し、返された原文を照合する。
録音制御のテストではマイクと外部アプリを代替し、実際のフォルダとメタデータを一時領域に作る。
[E1〜E3](features/flow.md) は実機専用。上のコマンドは Superwhisper を起動せず、貼り付けもしない。

## Evidence

`/tmp/vs-wake-merge.XXXXXXXX` の実行ごとのフォルダに、版、設定、合成音声、各 W のログ、
`W0.marker`、`merge.log`、`result.log` を残す。失敗・実装未対応・実機未確認を区別する。
実機では正解、録音波形、両エンジンの結果、貼り付け前後の画面記録を照合する。
個人の録音や本文をリポジトリに入れない。

## Cleanup

試行のプロセスは自身で終了する。常駐アプリには触れない。
実機では今回起動した検証版だけをメニューの「終了」で閉じる。記録は残す。
