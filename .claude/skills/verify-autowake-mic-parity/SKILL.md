---
name: verify-autowake-mic-parity
description: macOSのオートウェイク（自動録音）から出力までの経路を、マイク性能差・観測契約・引用と訂正の安全性を含めて検証する。Segmenter、StopWordCheck、StopWordDetector、LatestRecognition、SpeechGate、NoWakePolicy、WakeMergeを変更するときに使う。
---

# オートウェイクのマイク非依存検証

`AutoWakeLifecycle.tla` はオートウェイク開始から最終出力（ペースト出力、履歴保存、破棄または取消）までの状態機械を定義し、マイク性能差と観測・再開・引用・遅着の契約が守られるかを検査する。`harness/main.swift` は `V1`–`V16` を実 Swift コード（`Segmenter`、`StopWordCheck`、`TranscriptStopWordDetector`、`LatestRecognition`、`NoWakePolicy`、`WakeMerge`）に対して直接実行する。

## 守る規則

| 規則 | 平易な説明 | 破れたときの害 |
|---|---|---|
| `MicIndependentAutoWake` | どのマイクを使っても、オートウェイクは発話中に切れず、短い停止語も拾い、重複なく出力される。 | 低 SNR マイクで停止語が不発になり、発話中の照会連打や語尾揺らぎでの棄却が起き、結合結果が重複する。 |
| `NoQuoteOrCorrectionCut` | 引用中・文脈不明・訂正再開中・古い遅着結果のまま停止語で本文を切って送信しない。 | 「例は「ストップ」や言い直し中に本文が途中で切れて送信される。 |
| `CleanIdleReset` | 終了・取消・エラー後に `idle` へ戻ったとき、次回録音がクリーンな観測状態から始まる。 | Silero 縮退や保留状態が次回以降の録音へ持ち越され、長時間起動で認識率が落ちる。 |

## 検証項目（`V1`–`V16`、`C1`–`C6`）

### 全項目で合格が必須（`Ideal.cfg` / `Current.cfg` / `--baseline` `V1`–`V6` / `--noisy-mic` `V1`–`V16` / `C1`–`C6`）

- `V1` (`NoEarlySilence`): 再生音外で `Segmenter.push` が Silero の `detectedVoice` を統合し、高ノイズ床でも発話中に切断しない。
- `V2` (`NoStopVadMiss`): 一拍置いた低レベルの停止語（500 ms）も発話として検知して `Event.utterance` を閉じる。
- `V3` (`NoStopResumedDrop`): 閾値付近の単発ノイズ揺れで再認識済みの停止語を `resumedAt` ガードで棄却しない。
- `V4` (`NoGateFalseDrop`): `NoWakePolicy.activeAmplitudeThreshold` と `Segmenter.whisperRMS` 上限により低レベル発話を誤破棄しない。
- `V5` (`NoGarbledMerge`): `WakeMerge.merge` と `WakeMerge.retry` を全文一致で検査する（1 文字欠落の重複吸収、数字保護、意図的反復保持）。
- `V6` (`NoQuoteOrCorrectionCut` などの安全不変条件): 3 秒超録音の 210 ms 訂正ポーズ保護、引用符保護、長さ 0 の語尾「プ」の 90 ms 無音ガード、定常ファン時の Silero 訂正保護、`LatestRecognition.take` による遅着破棄を検査する。
- `V7` (`NoShortTailStopMiss`): 直前発話の閉鎖直後に来る無強調の短い停止語（210 ms）が `minSpeechMs` 未満で破棄されないこと。
- `V8` (`NoMidSpeechProbeStorm`): 高ノイズ床で Silero が発話を維持している間、`Segmenter.energySilent` の増加によって `StopWordCheck.shouldProbe` が発話中に発火しないこと。
- `V9` (`NoSileroTailResumedDrop`): `sileroTail` 中の低エネルギーな Silero 確率揺らぎが `onset` 経由で `sileroTail` 保護を迂回し、`resumedAt` で停止語を棄却しないこと。
- モデル上の `NoSileroStaleQueue` (`SileroStream.push`): 推論例外時に `pending` を消費して `failed = true` へ縮退し、`isAvailable` が偽になることを `legacy` 故障で再現する（ONNX 例外の実測は SwiftPM ハーネス対象外）。

### `/ateam review` 由来で追加した検査（`--noisy-mic` `V10`–`V14`、`C1`–`C5`）

- `V10` (`WakeMerge.merge`): 数字に挟まれた小数点（`1.2` と `12`）の 1 文字差を重複吸収しないこと。
- `V11` (`NoMidSpeechProbeStorm`): 480 サンプル入力と 512 サンプル Silero 窓のずれでスコアなしフレームが発生しても、発話中に `StopWordCheck.shouldProbe` が発火しないこと。
- `V12` (`NoPendingBlocksLimit`): `StopWordCheck.shouldEnd` が上限到達時（`atLimit == true`）に `pending == true` でも終了できること。
- `V13` (`HighPassFilter`): `NaN` サンプルが 1 つ混入しても次フレーム以降が `isFinite` へ復帰すること。
- `V14` (`NoWakePolicy.belowMinHandoff`): 高ノイズ床の純ノイズ（`roomNoiseRMS`）を誤通過させず落とすこと。
- `C1` (`NoQuoteStopBypass`): `useAlternatives` が未閉じ引用を防ぎ、`isolatedTail` が `primaryText == nil` を素通りさせず引用棄却を伝播すること。
- `C2` (ログ要求 2): 無音終了ログが `closeForDelivery`（内部で `seg.reset()`）の前に `seg.energySilent` を取得すること。
- `C3` (`NoWaitBodyHang`): `!d.heardSpeech` 分岐が無音時間だけに依存しない絶対上限を持つこと。
- `C4` (`NoSileroPermanentDegrade`): `SileroStream` が `failed = false` へ自動復帰する経路を持つこと。
- `C5` (HPF 連続性): `playbackSuppressed` 中に毎フレーム `detectionHPF.reset()` を呼ばないこと。

### 直接録音の停止語幻覚重複（`V15`–`V16`、`C6`、`Current.cfg`）

- `V15` (`WakeMerge.withoutStop`): 連続した末尾停止語（`ED ED`、`ストップ。ストップ。`）を引用を保ったまま除去すること（実録音 `1797995955`）。
- `V16` (`WakeMerge.merge`): ローカル本文が末尾まで揃っているとき（`complete: true`）、停止カット後のエコー幻覚重複（`んだ。人間は。`、`かりません。`）を残さないこと（実録音 `1797995992`、`1797995947`）。`WakeMerge.trimStopTail` では録音 `1797995992`（本文 3.30 秒、重複開始 3.60 秒）と `1797995926`（本文 2.2 秒、「トップップ。」開始 5.0 秒）相当の区間と、境界ちょうどの開始を検査する。
- `C6` (`NoStopTailHallucination`): `SuperwhisperModes.swift` または `DirectRecording.swift` が `meta.json` の `segments` 時刻を読み、`WakeCapture.swift` が文字一致 `withoutStop` だけでなく時刻・カット位置境界で末尾を切ること。

全 14 故障（すべて `legacy`）は `check.sh` がそれぞれ終了コード 12 で反例を出すことを個別に確かめる。

## 静かな劣化経路のログ要求

1. `StopWordCheck.receive` が `resumedAt` ガードで停止候補を棄却した理由と時刻。
2. `endSilence` による終了時の `threshold`、`floor`、`energySilentMs`。
3. `WakeMerge` が重なり検出に失敗して単純連結フォールバックへ落ちた事実。
4. `SileroStream` が実際に利用不能または推論失敗で縮退した事実。

## Run

1. **最初に実機で症状を観察・再現する。**
   `~/Library/Logs/voice-switch.log` で `threshold=`、`energySilentMs=`、`stop check:`、`dictation ended by ... silence`、`direct recording:`、`wake merge:` を時系列で照合し、録音音声と出力テキストを比較する。

2. **変更ごと（第 1 段、1 分以内）:**

   ```sh
   sh .claude/skills/verify-autowake-mic-parity/check.sh
   ```

   - `Ideal.cfg` と `Current.cfg`、`--baseline`（`V1`–`V6`）、`--noisy-mic`（`V1`–`V16`）、`C1`–`C6` はすべて合格。旧実装（`legacy`）の全 14 故障は個別に反例を再現する。
   - 正常基準と反例再現だけを手早く確かめるときは `--baseline-only` を付ける。

3. **PR の前のみ（第 2 段）:**

   ```sh
   sh .claude/skills/verify-autowake-mic-parity/pr-check.sh
   ```

   壊し版のみ確認する場合は `--mutants-only` を付ける。各 mutant は期待する特定の検査項目（`V5`、`V6`、`V1`）が落ちることまで確認する。

## 同期記録

| モデル / ハーネス部 | 対応コード |
|---|---|
| `AutoWakeStart` / `ConfirmAuto` | `Sources/voice-switch/MacApp.swift` (`Listener.consume`) |
| `floor` / `threshold` / `EndByEarlySilence` / `StopMissedByHighVAD` / `ShortTailStopMissed` | `Sources/voice-switch/Segmenter.swift` (`floor`, `threshold`, `isSpeech`, `rebaseFloor`, `push`, `stopWindow`) |
| `StopDroppedByResumedAt` / `SileroTailResumedDrop` / `MidSpeechProbeStorm` / `SuspectTransient` | `Sources/voice-switch/MacDictationSession.swift` (`StopWordCheck.receive`, `possibleTransient`, `observeFrame`, `resumeSpeech`, `shouldProbe`, `cut`) |
| `TranscriptStopWordDetector` / 90 ms 語尾ガード / 引用保護 | `Sources/voice-switch/StopWordDetector.swift` (`TranscriptStopWordDetector.detect`) |
| 遅着・世代不一致結果の破棄 | `Sources/voice-switch/LatestRecognition.swift` (`LatestRecognition.take`) |
| `SileroStaleQueue` | `Sources/voice-switch/SpeechGate.swift` (`SileroStream.push`) |
| `GateFalseDropByLevel` | `Sources/voice-switch/WakeSafety.swift` (`NoWakePolicy.activeSampleCount`, `belowMinHandoff`, `whisperSamples`) |
| `MergeGarbled` / `NoStopTailHallucination` | `Sources/voice-switch/WakeMerge.swift` (`WakeMerge.merge`, `WakeMerge.retry`, `WakeMerge.withoutStop`, `WakeMerge.trimStopTail`)、`WakeCapture.swift` (`WakeCapture.finish`)、`DirectRecording.swift` (`DirectRecording.finishDetailed`, `DirectRecording.record`)、`SuperwhisperModes.swift` (`awaitResult`, `superwhisperSegments`) |
| `GatePassToMerge` / `GatePassToHandoff` / 出力分岐 | `Sources/voice-switch/MacApp.swift` (`Listener.deliverMerged`, `handoff`) |

## 範囲外

- `SileroStream.push` の ONNX 推論例外注入テスト（`OnnxRuntimeBindings` 依存のため SwiftPM 単体テストへ分離）。
- 実マイク入力での 80 Hz / 100 Hz HPF 比較、CoreAudio 機器切替遅延、エコー除去の詳細は実音評価と `tests/voice-control/` に委ねる。
- Jev トリアージ、宛先指定送信、Sticky モード、HUD 描画期限（100 ms）は各専用スキルで扱う。

対象コードが変わった後の再同期には `/maintain-formal-verification-skill` を使う。