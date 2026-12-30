# Windows の handoff とトレイ（指摘 1・6・7・16）

## Sub-features
- 1: `RegisteredSuperwhisperHandoff.Sweep` は 10 分より古い WAV だけを消し、`mode-restore.json` と `mode-owner.lock` は残す。
- 6: Reload の停止が時間切れになったあと、古い実行が 0 で終わっても Error のまま残り、自動の再試行が走る。
- 7: ジャーナルの書き込みが 1 回失敗しても、次の行は設定したフォルダに書く。
- 16: `SpeechPowerShell` の診断は、子プロセスが終わった直後に出した最後の行も読む。

## How to get to it (user POV)
1: 自動の口述のあと 10 分以上たってからマイクを差し替える。そのあとウェイクワードで口述し、貼り付くかを見る。6: Superwhisper の結果待ちの間にマイクを差し替え、トレイが「停止中」のまま止まらないかを見る。

## Driving it with dotnet/VoiceSwitch.Windows.Tests
`mise exec -- make win-test`。macOS と Linux でも走る。次の行が PASS になる。

| 指摘 | 行 |
|---|---|
| 1 | `dictation handoff sweep keeps mode-restore.json older than 10 minutes` |
| 6 | `tray run end` で始まる 2 行（`TrayRunEndTests.cs`） |
| 7 | `dictation journal write after a failure stays in the configured folder` |
| 16 | `speech diagnostic reads the last line printed right before child exit` |

## Gotchas
- Windows の実機（powershell.exe、ファイルの共有違反、マイクの差し替え）はこのテストでは確かめられない。
