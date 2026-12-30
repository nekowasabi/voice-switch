# voice-switch のエージェント規則

| 規則 | 何が強制するか |
|---|---|
| 変更のあとは `sh tests/check.sh` を走らせる | なし（判断。TLA+ も走らせるときは `CHECK_FULL=1` を付ける。ほかの重い検査は `BUILD.md`） |
| commit 前に `mise exec -- sh tests/lint/ratchet.sh` で新規指摘を 0 にする | `.githooks/pre-commit`（CI は 2026-12-25 から停止中） |
| 検証スキルの文書に、書いた人の PC の絶対パスや「this box」「この Mac」を書かない。リポジトリからの相対パスと、足りない道具の名前を書く | `tests/budget.sh`（毎回の検査） |
| `anchors.tsv` の文を変えたら、モデルを読み直し、隣の `.tla` か `SKILL.md` の対応表も直す | `tests/test_model_anchors.py`（毎回の検査） |
| TLA+ モデルを持つ検証スキルには、前提にするコードの行を `anchors.tsv` に書く | `tests/test_model_anchors.py`（毎回の検査） |
| 新しい TLA+ モデルは `tests/check.sh` と `tests/voice-control/check.py` の `CONFIGS` に登録する | `tests/test_models_run.py`（毎回の検査の最初） |
| `tests/journal` に検査の id を足したら、`.cursor/skills/verify-dictation-journal/items.md` にも書く | `tests/test_journal_contract.py`（毎回の検査） |
| 製品コードの文字列を探す検査を増やさない。型を取り出して振る舞いを検査する | `tests/test_source_text_checks.py`（ファイルごとの件数が増えると落ちる） |
| 同じ検査が 2 回続けて落ちたら、3 回目の修正の前に、その検査が守る規則が今も利用者の求めるものかを書き出して確かめる | なし（判断） |
