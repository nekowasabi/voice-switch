---
name: verify-coreaudio-startup
description: macOS 版 Voice Switch の起動直後にマイク再構成で HUD が遅れる症状を実機で再現し、エコー除去、発話検出、Listener.halt、SystemAudioTap の変更後に CoreAudio のタイムアウトを検査する。
---

# Voice Switch の起動時の入力停止を検証する

リポジトリ直下で実行する。対象は macOS 26 以降のメニューバー版。Windows と音声ファイルの再生試験は対象外。[機能一覧](features/README.md)から目的を選ぶ。

## Launch

通常版で録音も貼り付けも終わった後、メニューの「終了」を選ぶ。使用中のアプリを自動で止めない。マイクとログ、Superwhisper の状態を共有するため同時検証は禁止。

```sh
V=.claude/skills/verify-coreaudio-startup/verify.py
MIC='Mic-j5 WebCam JVCU435'
"$V" doctor --mic "$MIC"
"$V" reproduce --mic "$MIC"
```

既存の `.build/VoiceSwitch.app` を検査する。未作成またはソース変更後は先に `make app` でビルドする。引数なしの `make` は通常版を入れ替えるので使わない。起動ごとに署名済みアプリを一時ディレクトリへコピーし、生成した JSON を `VOICE_SWITCH_CONFIG` に指定して `open -ng` で起動する。検証用の起動語と無操作のコマンドを使う。自動録音、外部送信先、貼り付けモードを設定しない。実際のマイクは開く。検証中は別の録音を開始しない。

指定マイクの `listening on`、構成変更、`paused`、再度の待ち受けと `tap: buffer` を確認してから終了する。プロセスの起動だけでは成功にしない。

## Doctor

`"$V" doctor --mic "$MIC"` は読み取り専用。通常版との重複、署名、実行権限、保留中のモード復元、入力名と出力先を検査し、実行ファイルの SHA-256 を出す。入力名は表示された候補から選ぶ。再現実績は上記 USB マイクと内蔵スピーカー。システムの既定入力は Wireless Mic Rx だった。

ログイン中の Mac で Python 3.9 以降を使う。マイク、システムオーディオ録音の許可と日本語音声認識モデルが必要。別プロセスから許可状態を推定せず、実行中の発話検出、再生音取得と音声受信を確認する。未許可なら「システム設定」→「プライバシーとセキュリティ」を確認する。初回の権限要求やモデル取得中の試行は判定に使わない。

## Drive

- `"$V" baseline --mic "$MIC"` でエコー除去無効時の入力を確認する。
- `"$V" reproduce --mic "$MIC"` は無効時が正常で、有効時に10秒以上停止し、同じ PID にエラー60が出たときだけ成功する。
- `"$V" check --mic "$MIC"` は修正後に使う。両条件で停止が10秒未満かつエラー60がない場合だけ成功する。

10秒は今回の約14秒の停止を切り分ける境界。HUD の許容遅延を意味しない。起動後19秒以内に再構成と音声受信が揃わないと検証失敗。21503cf 以降は、構成変更の通知から0.5秒以内に音が届けば入力を開き直さず、`audio configuration changed` と `paused` が出ない（`Listener.checkSilence`）。この場合の19秒の失敗は対象経路を通らなかったことを示し、製品の不具合とも合格とも判定しない。

## Evidence

実行時に表示する `$TMPDIR/voice-switch-startup-*/` に証拠を残す。`results.json` の各値は「構成変更通知から停止完了までの秒数、エラー60の有無」。各条件の `config.json`、`events.log`、`coreaudio.log` を照合する。先頭行は現地時刻、PID、実行パス、ハッシュ。アプリのイベント時刻は UTC、統合ログは現地時刻。起動語、入力名、発話検出、再生音取得の有無、再構成後の音声受信を確認する。

実機の通常の起動経路を使う。比較は設定単位であり、個々の API の因果関係や画面の描画時刻は判定しない。通常の設定ファイルを上書きしない。共有ログには検証記録が追記される。共有ログ全体を提出しない。

## Cleanup

各試行の終了時と例外時に、一時コピーの実行パスに一致する PID だけを終了し、一時コピーを片付ける。強制中断時は `ps -axo pid,comm` と `events.log` の PID・パスを照合し、残った検証版だけを終了する。証拠は残す。開始前に通常版を使っていた場合だけ `open -g "$HOME/Applications/VoiceSwitch.app"` で戻し、通常の起動語と新しい `tap: buffer` を確認する。

## Helpers

[verify.py](verify.py) が事前検査、起動、計測、終了を担当する。失敗時は終了コードと証拠の両方を確認する。機能の変更時は `/maintain-verification-skill` で一覧を更新する。
