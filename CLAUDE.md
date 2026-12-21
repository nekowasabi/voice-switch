# voice-switch のエージェント規則

| 規則 | 何が強制するか |
|---|---|
| 変更のあとは `sh tests/check.sh` を走らせる（TLA+ のモデルは押す前に `.githooks/pre-push` が CHECK_FULL=1 で回すので、ここでの走りはスキップされる） | `.githooks/pre-push` が push 時に同じ検査を走らせる。フックが無効なら `tests/check.sh` が止まり、`make hooks` を案内する |
| Muse の sticky は空欄から下書きへの変化を確認してから Return を押す。下書きが残れば送信成功と記録しない | `stickyDeliverField` と `sh tests/macos/StickyMode/run.sh`。実機での受信確認は別に行う |
| 話題の後に別の宛先がある場合や呼び名の区切りが消えた場合は、既定の Muse への自動送信を保留する | `TriageService.address` と `python3 tests/triage_service_cases.py` が送信先と確認待ちを検査する |
| 雑音中の停止試験では、雑音が消える前に停止を決定したことを確認する | `replay.grade` と `python3 tests/voice-control/replay_test.py` が終了時刻の直前・同時・超過を検査する |
| 理由の並びや件数より、利用者に必要な理由が表示されるかを検査する | `tests/triage_service/main.swift` の `checkCallNames` が確認待ちの理由と実際の送信記録を検査する |
| push 前に `mise exec -- sh tests/lint/ratchet.sh` を走らせ、shellcheck・ruff・pyright・Swift の新しい指摘を直す | `.githooks/pre-push` が push 時に ratchet を走らせる。`mise.toml` の shellcheck の版を ratchet と CI が読む。Swift の版が CI と違う機械では、ratchet が分岐元を同じコンパイラでビルドし、増えた指摘を落とす。CI の ratchet が CI=true で版違いも落とす |
| TLA+ のモデルが頼るコードの行を変えたら、モデルと `anchors.tsv` の目印を同じ変更で直す | `python3 tests/test_model_anchors.py` が、目印の行が消えたり順番が変わったりしたら落とす |
| 同じ検査が 2 回続けて落ちたら、3 回目の修正の前に、その検査が守る規則が今も利用者の求めるものかを書き出して確かめる | なし（判断） |
