---
name: verify-mic-resilience
description: macOS版VoiceSwitchの実機で、マイクメニューの応答、DJI Mic Mini 2Sの受信機を挿したまま送信機を充電・停止したときの予備入力と自動復帰、監視中のフリーズや再起動を検証する。
---

# VoiceSwitchのマイク障害を実機で検証する

## Launch

リポジトリ直下で実行。macOSのログイン中のデスクトップ、Python 3、Xcodeの開発ツール、マイクと音声認識の許可、操作元のアクセシビリティとSystem Eventsの操作許可が必要。通信ポートやログインは使わない。Windowsと音声ファイルの再生試験は対象外。

```sh
swift build -c release
V=.claude/skills/verify-mic-resilience/verify
app="$HOME/Applications/VoiceSwitch.app"
pgrep -x voice-switch
```

既存の1プロセスには、利用者が操作中でないときに限り、設定を変えない menu で接続する。複数なら中止。設定・マイク・ログ・ショートカットが共有されるため並列実行禁止。初回の専用テストアカウントでアプリ未導入なら、他のインスタンスがないことを確認して make app 後に次を実行する。普段の環境を上書きしない。

```sh
mkdir -p "$HOME/Applications"
test ! -e "$app" && ditto .build/VoiceSwitch.app "$app"
```

停止状態から起動するときだけ、一時設定を使う。既存アプリへの接続時はこのブロックを飛ばす。初回許可とモデルの準備が終わるまで待つ。

```sh
scratch=$(mktemp -d)
printf '%s\n' '{"wakeWords":["検証開始"],"locale":"ja_JP","command":"/usr/bin/true"}' > "$scratch/config.json"
open --env "VOICE_SWITCH_CONFIG=$scratch/config.json" "$app"
```

## Doctor

```sh
export VS_PID=$(pgrep -x voice-switch)
"$V" doctor
```

読み取り専用。単一PID、実行パス、ビルドUUID、直近5000行の待ち受け先、メニューバー応答を確認。READY が出ない場合は進めない。起動時刻より古いログは証拠にしない。許可不足なら「システム設定 → プライバシーとセキュリティ」で上記の許可を確認し再実行。起動後に再ビルドした場合は対象を再起動してから検証する。操作中は VS_PID を取り直さない。

## Drive

[機能一覧](features/README.md)から選ぶ。各行は独立した試験。後二つは送信機を操作できる人と、専用の検証環境で実施する。

```sh
"$V" menu
"$V" charge
"$V" cycle
```

## Evidence

出力先は ~/Library/Caches/voice-switch-verify/evidence/mic-*/ 。menu.txt に時刻・PID・UUID・操作・選択可能な項目・使用中表示・ログ上の入力先・所要秒数を記録。cycle.txt に操作指示、USB登録ID、入力変化、バッファの到着を保存する。操作指示の時刻と実際の操作時刻を区別し、実施者は充電表示と操作時刻を同じ場所に記録する。失敗は終了コードと標準エラーも残す。応答待ちが8秒を超えた場合は同じPIDから sample.txt の採取を試みる。8秒は操作用の打ち切りで製品の許容遅延ではない。

メニュー表示、実際の録音、音声認識は別に判定する。認識まで検証する場合は専用設定で各状態で「検証開始」と発話し、同時刻の認識結果を確認する。実データのログ全文を転載しない。模擬音声やモデル検査だけで実機合格にしない。再起動、監視失敗、送信機の状態不明は合格にしない。

## Cleanup

成功・失敗ともメニューは AXCancel で閉じる。操作が途中で止まったら対象メニューが開いたままかを確認し、そのメニューだけ閉じる。既存プロセスは終了しない。送信機と手動選択を元に戻す。専用起動した場合のみ、元のPIDと実行パスを照合し、次を実行する。自動再起動でPIDが変わっていたら停止操作を中止し報告する。

```sh
if [ "$(pgrep -x voice-switch)" = "$VS_PID" ] && [ "$(ps -p "$VS_PID" -o comm=)" = "$app/Contents/MacOS/voice-switch" ]; then
  kill -TERM "$VS_PID"
fi
```

専用起動分の終了を確認した後に限り、一時設定と空の作業ディレクトリを片付ける。証拠は残し menu.txt の末尾を確認する。

```sh
if [ -n "${scratch:-}" ] && ! pgrep -x voice-switch >/dev/null; then
  rm "$scratch/config.json" && rmdir "$scratch"
fi
```

## Helpers

実行可能な verify の全コマンドは上記に記載。実際の手動変更には同じリポジトリの verify-voice-switch-mac/mic-switch.sh を使う。詳細は機能一覧を参照。
