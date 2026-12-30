---
name: verify-audit-fixes
description: 2026-11-28 の監査（ponytail-audit）の指摘 1〜20 の検証。直った指摘が戻っていないかを検査し、残る指摘（5・8・9・17〜20）を直すときの手順を示す。macOS の検証スクリプト・TLA+ の行数予算・振り分け CLI（scripts/journal_triage.py）と、Windows の Superwhisper handoff・トレイ・ジャーナルを変える前と、直したと言う前に使う。
---

# verify-audit-fixes

監査の指摘を直しても、利用者に見える振る舞いが壊れないことを確かめる。指摘ごとの今の状態と検査は [features/README.md](features/README.md) にある。

## Launch

アプリは起動しない。検査は一時フォルダと偽のコマンド（PATH の先頭に置く shim）で動き、利用者の VoiceSwitch.app・キャッシュ・ネットワークには触れない。`make`・`make install`・`make stop` は使わない（利用者のアプリを入れ替えたり止めたりするため）。`make win-test` は使ってよい。

## Doctor

`mise exec -- sh .claude/skills/verify-audit-fixes/check.sh doctor`

## Drive

リポジトリのルートで、`mise exec -- sh .claude/skills/verify-audit-fixes/check.sh <名前>` を実行する。終了コード 0 が PASS。どれも今のコードで PASS になる。番号の検査が FAIL なら、ログの理由を読んで、指摘が戻ったのか道具が足りないのかを見分ける。

| 名前 | 確かめること |
|---|---|
| `baseline` | `sh tests/check.sh` が通る（守る振る舞い全体。120 秒以内） |
| `2` | swift build が失敗したら `verify-voice-switch-mac/verify.sh build` も失敗する |
| `3` | Swift の検査が落ちたら `verify-sticky-mode/verify.sh drive` も失敗する |
| `10` | `--no-context` でキャッシュした答えを、文脈ありの実行で使い回さない |
| `11` | Jev が 401 を返したとき、stderr に理由が出る（本文・アプリ名・タスク名は出さない） |
| `13` | HudBlip（125 行）・HudNoise（92 行）・MeetPause（120 行）が上限を 1 行でも越えたら `budget.sh` が落ちる |
| `all` | 上の全部 |

Windows の指摘（1・6・7・16）と 12 の Windows 側は `mise exec -- make win-test` が検査する。

残る指摘を直す手順:
1. 直す前に `check.sh baseline` を流し、`features/` の手順で指摘を再現させる。再現しなければ直さずに報告する。
2. 再現した手順を、直す前に FAIL になる検査にする。
3. 直す。足した検査と `check.sh baseline` が PASS になることを確かめる。
4. 構造を変えた修正（17〜19 の削除・統合）は `sh tests/equivalence.sh <直す前のコミット>` で前後を比べる。

## Evidence

各実行は `${VS_AUDIT_ROOT:-~/Library/Caches/voice-switch-audit}/<UTC 時刻>-<pid>/` に `summary.txt` と番号ごとの `.log` を残す。最後の行の `evidence` がその場所を指す。判定は終了コードと、利用者に見える結果（失敗が失敗として返るか、理由が表示されるか）で行う。件数や並びは比べない。

## Cleanup

一時フォルダと shim は終了時に `trap` で消える。証拠のフォルダは消さない。要らなくなったら、日付を見て古いものから手で消す。

## Gotchas

- 2 の検査は、前回のビルドが残っている状態を作ってから行う。空のフォルダでは `built-from.txt` を書けずにたまたま失敗するので、そのままでは不具合を見逃す。
- 3 の検査は `sh` の shim で TLC の段（anchors・check・break・finding）を飛ばす。TLA+ のモデルは `CHECK_FULL=1 sh tests/check.sh` で検査する。
