# 停止語の機能一覧

[共通手順](../SKILL.md) は、`stopHold` の行を除く全条件を一括で測る。

| 機能 | 再生条件 | 検証項目 |
|---|---|---|
| [一度で終了する](finish.md) | separate、inline、stop-alone | S1・S2・S4・S5 |
| [本文の続きを残す](continue.md) | quoted、pause | S3・S4 |
| [貼り付けの前に続きを話す](continue.md)（`stopHold`） | `replay_synthetic.py` の hold | S2h・S3・S5 |
| [動画再生中に操作する](playback.md) | video-stop、overlap | S1〜S5 |

追加試験では[雑音とクリック音](interference.md)の影響を確認する。
