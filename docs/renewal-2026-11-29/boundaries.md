# 8 つの境界の一覧（工程 1e、2026-11-29）

境界 = データが形を変えて受け渡される場所。作り替えでは、境界ごとに「入口で一度だけ型に変換する」場所を 1 つに決める。この表は、その前に今の姿を記録するもの。行番号は 2026-11-29 の main（99e8bca）で、サブエージェントの調査と私が読んだ箇所による。私が直接読んでいない行は「未確認」と書いた。

| # | 境界 | 書き手 | 読み手 | 外への副作用 | 既存データ | 今の確かめ方 | 移す順 |
|---|---|---|---|---|---|---|---|
| 1 | ジャーナル JSONL | Sources/voice-switch/DictationJournal.swift、dotnet/VoiceSwitch.Windows.Core/DictationJournal.cs | scripts/journal_triage.py、WakeSafety.swift（eligibleForTriage）、memo-inbox-add / memo-import | ファイル追記、1 件削除 | 利用者の過去の行（delivery 欠落を含む） | verify-journal-append、tests/journal、tests/test_journal_triage.py | 1（工程 3） |
| 2 | 振り分けの質問・応答・proposals | Resources/triage_questions.json、TriageService.swift、TriageFiles.swift | TriageClassifier.swift、journal_triage.py | proposals.jsonl 追記、送信 | proposals.jsonl、キャッシュ | verify-triage-execution、tests/triage | 1（工程 3、1 と一緒） |
| 3 | 設定 config.json | 利用者 | Config.swift、VoiceSwitchConfig.cs、journal_triage.py（journalDir だけ） | 起動の可否 | 利用者の設定ファイル | verify-config-launch（Mac のみ）、tests/parity | 2 |
| 4 | Jev の HTTP | PaneRoute.swift（requestJev）、journal_triage.py（ask_jev）、TmuxPaneRouter.cs | 同じ | 外部 API | なし | tests/triage、journal_triage のテスト（HTTP は模擬） | 3 |
| 5 | 外部プロセス | PaneRoute.swift（tmux 5 秒）、MacApp.swift（open、osascript ほか）、DictationRuntime.cs（SAPI の PowerShell 子）、SuperwhisperHandoff.cs | 同じ | プロセス起動、貼り付け | なし | verify-voice-switch-mac、verify-voice-switch（Windows） | 4 |
| 6 | Superwhisper 連携 | MacApp.swift、SuperwhisperModes.swift / .cs、SuperwhisperHandoff.cs | 同じ | モード切替、mode-restore.json | Superwhisper の設定と録音 | verify-voice-switch-mac、verify-voice-switch | 4 |
| 7 | OS・機器・IPC・環境変数 | CoreAudio、AXUIElement、CGEventTap、Windows の NamedPipe（TrayIpc.cs）、WinMM / WASAPI | 同じ | マイク、HUD、トレイ | なし | verify-mic-*、verify-hud-*、verify-meet-pause* | 5 |
| 8 | 言語をまたぐ取り決めと検証 | tests/parity、tests/core_sources.py、tests/verification_coverage.py | 全言語 | なし | fixtures | tests/check.sh | 全工程で横断 |

## 境界ごとの既知の問題

- 1 と 2: 記録の delivery は配送の前に書かれ、後で直らない（MacApp.swift:961）。ペインや欄に届いた発話が振り分けに渡る（DeliveredNotListed、採用済み）。状態機械は .claude/skills/verify-voice-switch-mac/boundary/。
- 2: Swift のキャッシュは context を書かず、Python は context の一致を再利用の条件にする（journal_triage.py の再利用条件、未確認）。取り違えではなく、問い直しになるだけと見ている（未検証）。
- 3: 未知のキーは Swift も C# も黙って無視する。決めたこと: 起動時は警告のログ、--check と検査で拒否。Windows には起動互換の検査が無い。
- 6: 短縮名に Path.GetFullPath をかけてから判定していたため、本物の 8.3 名は長い名前に戻り、短縮名の分岐は実機で選ばれなかった（2026-11-29 のテスト修正で判明）。PR #110 で修正済み。判定と送信は同じ IntakePath で .. と区切りを文字の上だけでたたみ、8.3 名を展開しない。前の版が ProgramData に残した mode-restore.json も、移行後に一度だけ戻す。Windows の実機での 8.3 名の確認は未検証。
- 5: C# の tmux 呼び出しに期限が見当たらない（TmuxPaneRouter.cs、未確認）。要求から応答までの期限と、終了時の出力の回収は別の取り決めにする。
