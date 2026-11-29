# マージの条件（2026-11-29）

PR を人の確認なしでマージしてよいかを、`python3 tests/merge_gate.py origin/main` が 1 行で答える。`auto: …` なら終了コード 0、`human: …` なら 1 で、`human` には当てはまった理由をすべて並べる。

## 人の確認が要る PR

次のどれかに当てはまる PR は、人がマージする。

1. 既にある検査ファイルを変える、または消す（名前の変更も含む）。検査ファイルの範囲は `tests/diff_rules.sh` の `check_re` と同じで、`tests/`、`dotnet/VoiceSwitch.Windows.Tests/`、`.claude/skills/verify-*`、`.github/`、`Makefile` を指す。新しい検査ファイルを足すだけなら当てはまらない。
2. lint の基準（`tests/lint/*-baseline.txt`）に行が増える。行を消すだけなら当てはまらない。
3. 依存か CI に触れる。`Package.swift`、`Package.resolved`、`Vendor/`、`*.csproj`、`Directory.Build.props`、`.github/` が対象になる。
4. 規則の文書に触れる。`docs/renewal-*/` と `CLAUDE.md` が対象になる。
5. `tests/boundary_entries.py` の登録表（JSON を読んでよい場所の一覧）が変わる。
6. `tests/diff_rules.sh` が落ちる。本番コードと既存の検査ファイルを同じコミットで変えた場合と、抑制を足した場合がこれに当たる。
7. 判定できない。base が見つからない場合などで、迷ったら人に回す。

## どの PR にも要ること

必須の検査 `check` と `windows` が、main に追いついたブランチで通ること。これは main の保護が強制する。`merge_gate.py` はこれを見ない。

## CI での表示

macOS の CI は PR ごとに判定を表示する。必須の検査ではなく、`human` でも検査は落ちない。

## 自動マージ

GitHub の自動マージは今は切ってある。`auto` の PR に自動マージを使うかは、利用者が決める。
