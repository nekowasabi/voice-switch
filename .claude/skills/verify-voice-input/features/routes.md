# 曖昧な依頼

## Sub-features

依頼の種類が同点、僅差、未設定の種類が上位、どれも不確か、種類なし、意図不明を区別する。

## How to get to it (user POV)

「下書きを明日用意して」と話し、依頼の種類が曖昧なときは本人が選ぶまで送られないことを確かめる。

## Driving it with --simulate

`full` の [routes.py](../routes.py) が `--simulate - --triage-fixture` で分類の返答を固定する。種類に迷う依頼も、依頼かどうか分からない発話も確認待ちにする。いずれも `sent.txt` は空。明確な対照例は同じ猶予 0 秒で、待つ場合と [すぐ送る] を選ぶ場合を試す。各 1 回だけ届き、`--proposals` の `send_starts` は順に `timer` と `manual` を 1 回ずつ数える。

## Gotchas

同一送り先の連続送信制限が判定を隠さないよう、ケースごとに新しいホームを使う。固定した判定の扱いを検証する。分類器が音声から意図を正しく推定する割合は測らない。

`needs_local` と `keep_note` に 0 未満または 1 を超える値を渡した場合は、`sent.txt` と `memo.txt` の両方が空で確認待ちになる。`keep_note` が 1 の対照例だけはメモに一度記録する。送り先を変更してから元に戻す再起動試験は `python3 tests/triage_service_cases.py` で確認する。
