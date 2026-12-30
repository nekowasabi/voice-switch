# 機能マップ（監査の指摘 1〜20）

「直した」は、右の検査が今のコードで通ることを指す（15 は検査が無く、消したことだけを確かめた）。「残る」は、コードに指摘の形が残っていることを読んで確かめたもので、再現したのは 9 と 18、8 の一部だけ。

| 指摘 | 内容 | 状態 | ファイル | 検査 |
|---|---|---|---|---|
| 1 | Windows の掃除が mode-restore.json を消す | 直した | windows-handoff-and-tray.md | `make win-test` |
| 2, 3 | 検証スクリプトが失敗を隠す | 直した | verification-harness.md | `check.sh 2`, `check.sh 3` |
| 4 | Mac で 2 つの handoff が同時に追記すると行が欠ける | 再現せず（PR #91） | journal.md | 手順のみ |
| 5 | HUD が、送れなかったウェイクアクションにも ✓ を出す | 残る | delivery-and-hangs.md | 手順のみ |
| 6, 7, 16 | Windows の Reload 停止・ジャーナルの書き先・診断 | 直した | windows-handoff-and-tray.md | `make win-test` |
| 8 | 子プロセスを期限なしで待つ | 一部残る | delivery-and-hangs.md | 直した分は `check.sh baseline` と `make win-test` |
| 9 | Mac の音声フレームのキューに上限が無い | 残る | delivery-and-hangs.md | 手順のみ |
| 10, 11 | 振り分け CLI のキャッシュと失敗理由 | 直した | triage-cli.md | `check.sh 10`, `check.sh 11` |
| 12, 13, 14, 15 | 実行されないテスト・予算・古いバイナリ・落ちない証明 | 直した | verification-harness.md | 13 は `check.sh 13`、12 と 14 は baseline と `make win-test` |
| 17, 19, 20 | 削除・統合・増え続けるもの | 残る | cleanup.md | baseline と equivalence |
| 18 | 検査のほかに呼ぶ所の無い、ジャーナルの削除 API（Mac と Windows） | 残る | journal.md | `verify-journal-append` |
