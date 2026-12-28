# 経路: 始め方 × 終え方

## Sub-features

始め方: S1 オートウェイク（呼びかけなし）、S2 ウェイクワード、S3 Cmd+J（Superwhisper を手動で開始）。
終え方: E1 Cmd+J、E2 停止語、E3 無音、E4 Esc。

| 項目 | 経路 | 合格条件 | 状態（2026-12-20） |
|---|---|---|---|
| P1 | S1 → E1 | 話し始めたときのアプリに本文が一度だけ入り、HUD が成功になる。録音のモードは input-voice-switch のまま | 未検証（2026-12-20 の合格は、2026-12-23 に削除した直接録音の経路で測った） |
| P2 | S1 → E2 | 停止語を除いた本文が一度だけ入り、HUD が成功になる | 合格（2026-12-23、録音検証スクリプト（削除済み。`e639bd9` の `docs/experiments/stop-word/record_merge.py`）で例文 20 文を声で録音、重複と欠落なし）。ただし録音のモードは整文なしの `input-raw` |
| P3 | S1 → E3 | 入力せず、履歴に一件残り、HUD が保存表示になる（R4 と同じ決まり） | 合格（07:44:53 のログ）。2026-12-20 に利用者が「貼らずに保存」のまま残すと決めた。咳や独り言が入力されるのを防ぐため |
| P4 | S1 → E4 | 何も入らず、録音が止まり、L1 が成り立つ | 未検証 |
| P5 | S2 → E1 / E2 / E3 | 冒頭のウェイクワードの直後から末尾まで一度だけ入る | 未検証（R5 は WezTerm のみ） |
| P6 | S3 → E1 | Superwhisper が default モード（自動貼り付け）で録音し、本文が一度だけ入る。HUD は録音 → 成功 | 不合格（07:00:34 は input-voice-switch で録音され、入らなかった）。Cmd+J の処理を戻したあとは未検証 |
| P7 | S1 の結果待ちの間に Cmd+J | voice-switch が結果を待つ間は、Cmd+J がモードを変えない。前の発話は入るか履歴に残る | 未検証 |
| P8 | Cmd+J を 0.3 秒以内に 2 回、または 1 秒おきに 4 回 | 本文が重複も欠落もしない。録音が残らない | 未検証（モデル DictationOutput の mash は合格） |

## How to get to it (user POV)

文字を入れられる欄にカーソルを置いて話す。Cmd+J は Hammerspoon（`~/.hammerspoon/modules/text_selection_hotkey.lua`）が受け、0.3 秒待ってから Option+Shift+J を Superwhisper に送る。voice-switch がモードを持っている間は送るだけで、持っていない間は先に default モードへ切り替える。

## Driving it with verify.py

```sh
.claude/skills/verify-realtime/verify.py cmdj     # P1: 合成音声で S1、本物の Cmd+J で E1、TextEdit に 2 回
.claude/skills/verify-realtime/verify.py repeat   # R2/R3: Option+Shift+J を直接押す
.claude/skills/verify-realtime/verify.py history  # P3: 無音で終えて履歴だけに残る
```

`opaque` は P1 と P2、断られる場合を走らせる（SKILL.md）。`cmdj` は Cmd+J を押したあと `~/Library/Logs/hammerspoon-cmdj.log` に「cmdj: pressed」が増えたことを確かめる。増えなければ Hammerspoon を通っていないので不合格にする。P4〜P8 を走らせる入口はまだ無い。

## Gotchas

- `verify.py` は `.build` のアプリを一時設定で起動する。常駐版と利用者の設定での動きは、この検証では未検証のままになる。
- Cmd+J の経路には 0.3 秒の待ちと lsof の問い合わせが入る。Option+Shift+J を直接押す検証の合格を、Cmd+J の合格として数えない。
- Superwhisper のモードの JSON を変えたら、Superwhisper を再起動するまで反映されない。
- 録音のモードは `activeModeKey` ではなく、録音フォルダーの `meta.json` の `modeName` で確かめる。
