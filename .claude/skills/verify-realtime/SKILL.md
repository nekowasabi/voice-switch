---
name: verify-realtime
description: macOS版VoiceSwitchの自動録音、Superwhisperのリアルタイム表示、トグル確定、連続貼り付け、履歴とHUDを実機で検証する。
---

# VoiceSwitch の実機検証

## Launch

このリポジトリのルートで `make app` を実行する。検証用のマイクと画面を占有するので常駐版は待機中に終了し、Superwhisper だけ起動しておく。録音と外部整文を許可された静かな環境で実行する。テスト音声や周囲の音が Superwhisper に残る。スピーカーを使い、入力ソースは ABC にする。専用モードのキーは input、表示名は input-voice-switch、リアルタイム有効、自動貼り付け無効。録音トグルは Option+Shift+J。

## Doctor

`.claude/skills/verify-realtime/verify.py doctor` でビルド、競合プロセス、モード、権限、音声とショートカットを確認する。マイクと音声認識の許可は起動時に listening on と実際の音声認識で確認する。許可が不足したらシステム設定のプライバシーとセキュリティで許可し再検査する。

## Drive

[検証一覧](../../../verify/realtime/README.md)に従い、下記を順に単独で実行する。各回で一時設定とジャーナルを作り、ビルド済みアプリを起動、待受ログを確認後にテキストエディットで再生する。マイクに再生音が届くよう試験設定だけエコー抑制を切る。

```sh
.claude/skills/verify-realtime/verify.py repeat
VS_TEST_IME=com.justsystems.inputmethod.atok36.Japanese .claude/skills/verify-realtime/verify.py history
```

WezTerm はウィンドウを一つにして、ローカル tmux に接続しておく。セッション名は `tmux list-clients -F "#{client_session}"` で確認する。例は `VS_TEST_SESSION=wezterm .claude/skills/verify-realtime/verify.py wezterm`。シェルを介さず入力をファイルに保存する専用ペインを作り、終了時に元のウィンドウに戻して試験ペインだけを閉じる。試験中は入力しない。複数モードの activationApps に WezTerm がある場合は意図しない自動切り替えに注意する。

## Evidence

表示された /tmp/vs-realtime-* に設定、台本音声、操作前後と発話中の画像、書類の変化、ログ、journal.jsonl を保存する。R1 は発話中の Superwhisper 画像を確認するまで未判定。通常の設定や実データをコミットしない。

## Cleanup

終了時に起動した PID と試験書類だけを閉じる。証拠は残す。テスト前に常駐版を止めた場合は `open ~/Applications/VoiceSwitch.app` で再開する。Superwhisper は手動録音との取り違えを避けるため、残った録音の所有者を確認する。

## Helpers

`verify.py` が下記の補助プログラムを実行する。単独での確認には `swift .claude/skills/verify-realtime/windows.swift doctor` を使う。
