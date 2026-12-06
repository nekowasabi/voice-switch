# 自動録音の「聞いています」HUD を 0.5 秒で出す

## 目的

自動マイクが話し始めを捉えたことを、話し始めから 1 秒以内（目標 0.5 秒）に HUD で知らせる。
録音の開始・破棄・貼り付けの判定は今のまま変えない。

## 事実（2026-12-03 の実測。~/Library/Logs/voice-switch.log）

- 直近 1 週間の自動録音 237 件で、話し始めから HUD まで中央値 3.04 秒、最短 1.74 秒。1 秒以内は 0 件。
- 内訳: HAL 判定 1.5 秒（MacApp.swift の `minVoiceSeconds`）で録音が開き、一致確認（Apple Speech と Whisper）が中央値 1.27 秒。
- 2026-10-31 に、声を聞いた時点で出していた `.hearing` 表示を削除した（57852c9）。11 分で 61 回出て、本物の録音は 4 件だったため。
  今回の変更はこの判断の一部を戻すので、同じ点滅を繰り返さない仕組みが要る。

## 形の比較

| | 案 1（採用）: 表示だけ先に出す | 案 2: 録音を早く開く |
|---|---|---|
| 変えるもの | HUD の段階に `.listening` を足す。録音の判定は変えない | `minVoiceSeconds` を 0.3 秒に下げ、未確認でも `.recording` を出す |
| 状態の持ち主 | 声の続いた長さは `MacDictationSession`、表示は frame loop の `defer` だけ | 録音の開閉と表示が同じ判定に依存する |
| 物音のときの害 | 灰色の「聞いています」が短く出て消える | 物音で録音が開き、文字起こしが走り、次の録音が「前の録音を文字起こし中」で止まる |
| 検証への影響 | verify-hud-blip の不変条件を「録音中 HUD」に絞る | verify-hud-blip と verify-hud-noise の両方を作り直す |

案 1 を採る。表示と録音の判定を分けておけば、表示のしきい値を変えても録音は壊れない。

## 表示の規則（案 1）

1. 待機中、または開いたが一致確認が済んでいない自動録音の間、次の 2 つが両方 0.3 秒以上続いたら `.listening` を出す。
   - Silero VAD が声と判定した時間（物音・打鍵・ドアを落とす。旧 `.hearing` はエネルギーと HAL だけで判定していた）
   - HAL 判定がオン（スピーカーの再生を落とす。`echoCancellation: false` のときはこの条件を外す）
2. 一致確認が通れば、今どおり `.recording`（赤）に変わる。
3. フレーズが終わり（無音が `hangoverMs` 続く）、録音が開いていなければ `.idle` に戻す。開いたが確認できずに捨てた録音も `.idle`。
4. superwhisper がマイクを使っている間など、`automaticWakeBlock()` が「声が無い」以外の理由で止めているときは出さない。
5. 見た目は録音中と区別する（灰色のマイク）。物音で出ても「録音した」とは読めないようにする。

## 手順（各段の最後に検査を置く）

0. Silero の負荷を測る。今は `macOS.actions` があるときだけ待機中に走らせている（MacApp.swift の 1868 行付近）。
   常時走らせたときの 1 フレームあたりの時間をログに出し、30 ms のフレームの 10% 未満なら進む。超えたら手順を見直す。
1. Core に純関数 `earlyVoice(sileroMs:halMs:gateOn:) -> Bool` を足す。しきい値 300 ms は定数で置く（設定項目にはしない）。
   検査: tests/macos/HudView に表の検査を足す。
2. `DictationPhase.listening` と `HUDLabel.listening` を足し、`hudView` に `(.listening, nil) -> (.listening, nil)` を足す。delivery の表示が優先。
   検査: `sh tests/macos/HudView/run.sh`、HUDScreen の全グリフ検査、parity の契約（platform_parity.json）。
3. MacDictationSession に Silero と HAL の連続時間を持たせ、frame loop の `defer` で規則 1〜4 を使う。表示の持ち主は `defer` の 1 か所だけにする。
   検査: verify-voice-switch-mac の `--simulate` で、話し声の音源は話し始めから 0.5 秒以内に `hud: listening`、咳と打鍵の音源（tests/cough-filter）は `hud: recording` が出ない。
4. verify-hud-blip を直す。`NoiseNeverShowsHud` を「物音は録音中 HUD を出さない」に絞り、「物音で出た `.listening` は音が止めば消える」を足す。
   HudBlip.tla は上限 104 行で今 104 行なので、行を増やさずに書き換える。SKILL.md と statechart.md も合わせる。
   検査: `check.sh mac`、`break.sh`（旧規則の写しが落ちること）。
5. 解析スクリプト（scratchpad の hudlat.py）を scripts/hud_latency.py として置き、`hud: listening` までの時間と、
   録音につながらなかった `.listening` の回数を出す。
6. `sh tests/check.sh`（120 秒以内）を通して PR にする。

## 合格の基準（実機、1 日使った後）

- 話し始めから HUD まで: 中央値 0.5 秒以下、9 割が 1 秒以下（scripts/hud_latency.py）。
- 録音につながらなかった `.listening`: 10 分あたりの回数を出して利用者が判断する。10/31 の 61 回/11 分を基準に比べる。
- 録音の件数と貼り付けの結果は変わらない（録音の判定に触れていないため）。

## 追加の要件（2026-12-03）

- 自動録音の録音中HUDは青（`.autoRecording`）、ウェイク語とホットキーの録音は赤のまま。
- Windows の HUD にも `AutoRecording` のグリフだけを足した（グリフ名の対応検査のため）。使い始めるのは移植のとき。

## 範囲外

- Windows 版（DictationRuntime.cs の PublishPhase）。Mac で合格してから別 PR で移す。それまで platform_parity.json に差分として記録する。
- 録音そのものを早く開くこと（案 2）。
- しきい値を設定ファイルで変えられるようにすること。
