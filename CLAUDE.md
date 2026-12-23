# voice-switch のエージェント規則

| 規則 | 何が強制するか |
|---|---|
| 変更のあとは `sh tests/check.sh` を走らせる | `.githooks/pre-push`（push 時に `CHECK_FULL=1` で TLA+ も実行） |
| push 前に `mise exec -- sh tests/lint/ratchet.sh` で新規指摘を 0 にする | `.githooks/pre-push` と CI |
| `anchors.tsv` の文を変えたら、モデルを読み直し、隣の `.tla` か `SKILL.md` の対応表も直す | `tests/test_model_anchors.py`（毎回の検査） |
| 新しい TLA+ モデルは `tests/check.sh` と `tests/voice-control/check.py` の `CONFIGS` に登録する | `tests/test_models_run.py`（毎回の検査の最初） |
| 同じ検査が 2 回続けて落ちたら、3 回目の修正の前に、その検査が守る規則が今も利用者の求めるものかを書き出して確かめる | なし（判断） |
