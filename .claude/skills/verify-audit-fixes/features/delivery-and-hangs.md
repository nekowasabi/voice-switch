# 配送の表示と固まり（指摘 5・8・9）

## Sub-features
- 5（残る）: Mac の HUD は、届かなかった口述（`tokenEnv` 未設定の POST、失敗したコマンド、捨てた録音）に ✓ を出さない。今は `handoff` が `executeWakeAction` の結果を捨て、捨てた録音でも `.delivered` を返す。コマンドは `/bin/sh` の起動だけを見るので、戻り値を見ても、存在しないコマンドは成功に見える。
- 8: 子プロセスが固まっても、5 秒で諦めて次の口述を受け付ける。`PaneRoute.swift` と Windows の `TmuxPaneRouter` の tmux は直した。Mac の `stickyTmux` と `Macrowhisper.run` は今も期限なしで待つ。依頼を送るコマンド（`Platform.runCommand` と `runURLProcess`）も期限なしで、固まるとその依頼が送信済みにも失敗にもならない。
- 9（残る）: Mac の音声フレームのキューに上限があり、`macrowhisper` が固まってもメモリが増え続けない。

## How to get to it (user POV)
5: `tokenEnv` に存在しない環境変数名を書いた POST アクションでウェイクし、HUD とログを見る。8: tmux の代わりに固まる偽物を PATH に置いて口述し、次の口述が受け付けられるかを見る。

## Driving it with verify-voice-switch-mac
- 守る振る舞い: `verify-voice-switch-mac` の `build` → `run`（`--simulate`）で、今の正常系の口述が届くこと。
- 5: `config.safe.json` を写して、存在しない `tokenEnv` の POST アクションを足して `run` する。アクションには文字起こしが要るので、Superwhisper を使う（利用者に伝えてから走らせる）。ログに「delivered」が出ず、HUD の状態が失敗になることを確かめる。
- 8: 直した分は `check.sh baseline` の `swift macOS dictation session` と `make win-test` の `process deadline` の行。残る分は偽物のコマンドを使って `run` し、5 秒ほどで次の発話が処理されることをログで確かめる。`macrowhisper` は `sleep 60` するだけでよい。`tmux` は `list-clients` に正しく答え、`load-buffer` で固まるものにする（全部で固まると、`stickyTmux` の前に 400 ms で打ち切られる）。依頼を送るコマンドは `verify-voice-switch-mac` の依頼の駆動で、`sleep 60` にして見る。
- 9: `macrowhisper` を `sleep 60` の偽物にして 30 秒以上の音声を流し、プロセスのメモリ（`ps -o rss`）が上限で止まることを確かめる。

## Gotchas
- 8 の残りと 9 は、症状をまだ再現していない。直す前にこの手順で再現しなければ、直さない。
- 利用者の VoiceSwitch.app は止めない。`--simulate` のバイナリは別のビルドパスに作る（verify-voice-switch-mac の build がそうしている）。
