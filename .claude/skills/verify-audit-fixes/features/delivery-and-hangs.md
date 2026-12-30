# 配送の表示と固まり（指摘 5・8・9）

## Sub-features
- 5（残る）: Mac の HUD は、届かなかった口述（`tokenEnv` 未設定の POST、失敗したコマンド、捨てた録音）に ✓ を出さない。今は `handoff` が `executeWakeAction` の結果を捨て、捨てた録音でも `.delivered` を返す。コマンドは `/bin/sh` の起動だけを見るので、戻り値を見ても、存在しないコマンドは成功に見える。
- 8: 子プロセスが固まっても、5 秒で諦めて次の口述を受け付ける。`PaneRoute.swift` と Windows の `TmuxPaneRouter` の tmux は直した。Mac の `stickyTmux` と `Macrowhisper.run` は今も期限なしで待つ。依頼を送るコマンド（`Platform.runCommand` と `runURLProcess`）も期限なしで、固まるとその依頼が送信済みにも失敗にもならない。
- 9（残る）: Mac の音声フレームのキューに上限があり、`macrowhisper` が固まってもメモリが増え続けない。

## How to get to it (user POV)
5: `tokenEnv` に存在しない環境変数名を書いた POST アクションでウェイクし、HUD とログを見る。8: tmux の代わりに固まる偽物を PATH に置いて口述し、次の口述が受け付けられるかを見る。

## Driving it with verify-voice-switch-mac
- 守る振る舞い: `verify-voice-switch-mac` の `build` → `run`（`--simulate`）で、今の正常系の口述が届くこと。
- 5: `config.safe.json` を写し、存在しない `tokenEnv` の POST アクションと、`dictation.superwhisperMode` に自動貼り付けなしのモードを足して `run` する。Superwhisper を使うので、利用者に伝えてから走らせる。ログに `dictation action … failed: environment variable … is not set` が出た実行だけを数える（出なければ POST の手前で止まっている）。そのあとに `delivery: done` が出ず、`delivery: failed` が出れば直っている。
- 8: 直した分は `check.sh baseline` の `swift macOS dictation session` と `make win-test` の `process deadline` の行。残る分は次の偽物で見る。偽物には呼ばれた時刻をファイルに書かせ、呼ばれていない実行は数えない。
  - `macrowhisper`: `config.safe.json`（`dictation` が無いこと）に `"macrowhisper": {"bin": "<sleep 60 する偽物>", "activeAction": "x"}` を足し、ウェイクワードを 8 秒空けて 2 回言う音声で `run` する。直れば `heard: … -> wake` が 2 行出る。
  - `stickyTmux`: `tmux` を、`list-clients` には正しく答えて `load-buffer` で固まるものにする（全部で固まると、手前の 400 ms の打ち切りで止まる）。`dictation` と `macOS.stickyWakeWords` のある設定、Superwhisper の自動貼り付けなしのモード、前面の端末が要るので、利用者に伝えてから走らせる。
  - 依頼を送るコマンド: `sleep 60` にする。次の発話は止まらないので、5 秒ほどでその依頼が失敗になることを見る。
- 9: 8 と同じ `macrowhisper` の設定と偽物で、ウェイクワードの後に 36 秒の無音が続く音声を `SIMULATE_REALTIME=1` を付けて `run` し、`ps -o rss=` を 3 秒ごとに見る。付けないと全フレームを最初に積むので、増え方が見えない。直す前は約 65 KB/秒で増え続け（36 秒で約 2 MB）、固まらない偽物では増えない。

## Gotchas
- `macrowhisper` の 8 と 9 は 2026-12-31 に再現した（2 回目のウェイクワードが処理されない、メモリが増え続ける）。8 のほかの 2 つはまだ再現していない。偽物が呼ばれたのに症状が出なければ、直さない。
- 利用者の VoiceSwitch.app は止めない。`--simulate` のバイナリは別のビルドパスに作る（verify-voice-switch-mac の build がそうしている）。
