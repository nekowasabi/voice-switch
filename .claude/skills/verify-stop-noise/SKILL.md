---
name: verify-stop-noise
description: macOSの停止語が一瞬オレンジ表示になって録音に戻るとき、またはStopWordCheck・音量判定・再認識を変更したときに、単発の非音声後に停止が確定するかSwift実装を有界全探索する。
---

# 物音が一度入っても停止できるか

守る性質は一つ。停止候補を表示できた後、話し直しがなく、同じ語末の再認識が成功するなら、単発の物音の後に無音が9フレーム続くまでに停止位置が確定すること。破ると録音が続き、停止語まで本文に混入する。

## Run

1. **最初に実機版で症状を観察・再現する。** 元の不具合を確認できない場合は未検証として記録し、後段の結果で代用しない。常駐版は入れ替えない。2026年12月18日09:35の実機ログとインストール済み版の隔離再生で確認済み。再現条件は下記。修正時は変更前の証拠を先に確認する。
2. **変更ごと** にリポジトリ直下で次を実行する。Apple Swift 6.4.4（swiftlang-6.4.4.3.6）、arm64 macOSで確認。対象のSwiftソースを一時ビルドし、そのまま検査する。終了値0は範囲内の全入力で確定、1かつ `FAIL` は反例。ビルド失敗・事前条件違反・ツールの不一致は検査環境を確認する。

   ```sh
   sh .claude/skills/verify-stop-noise/run.sh
   ```

3. **PR前** にだけ、次も順に実行する。壊し版は一時コピーで単発音の再確認を無効にする。ピーク15と32で新たに停止不能になることと、元の結果に戻ることを確認する。壊し版の検出成功は本体の合格を意味しない。実バイナリは一時ホームで再生する。出力の `complete` と `correct` がともに真で、単発音と環境音では `StandaloneStop`、引用と短い間の後の言い直しでは停止語で終了しないことを確認する。再生コマンドの成功だけでは合格にしない。

   ```sh
   sh .claude/skills/verify-stop-noise/mutation.sh
   swift build -c release --product voice-switch
   python3 -B tests/voice-control/replay.py --case auto-click-stop --case auto-room-stop --case quoted --case pause --audio-dir .build/stop-noise-audio
   ```

## 実機と代替経路

- 自動録音中に本文の後で「ストップ」または「ed」を言い、話し直さない。`~/Library/Logs/voice-switch.log` で同一録音の `matched=heard`、`hud: stopping`、録音復帰、終了理由を時系列で照合する。HUD行には録音IDがないため前後のセッション境界も照合する。
- 再現時は09:35の保存音声を16 kHz・モノラル・16ビットに変換し、5.760秒から400 Hz、ピーク32の正弦波を30ミリ秒重ねた。修正前は無加工とピーク6で停止し、32で無音終了した。修正後はすべて停止語で終了し、本文に停止語が残らないことを確認する。`tests/voice-control/replay.py` の隔離設定と100ミリ秒供給を使い、必ず `--simulate 音声ファイル replay` で再生する。通常起動や実送信は禁止。個人音声は登録しない。
- マイク切替時は `falling back to`、認識失敗時は `recognizer=failed` の行を確認。Sileroが利用不能でHALに切り替わった場合と推論失敗時も、それぞれ経路が分かるログを最低1行要求する。現行の `SileroStream.push` は失敗時に空・部分結果を返し得る。行がなければ判別不能と報告し、無音の証拠にしない。

## 同じプロセスで録音を繰り返す

2026年12月18日10:13の実機ログでは自動録音が順に停止語、停止語、手動で終了した。2回目の文字起こしには「ED」が残った。一度ずつ起動する試験だけでは録音間のしきい値の違いを見落とす。

- 10:13の3回目の保存録音から最初の停止語を含む先頭6.3秒を取り、無音3秒を足す。ウェイクワードありの試験では、`quoted.wav` の先頭2秒を各回の前に付ける。各条件で同じ区間を3回連結した1ファイルを作り、1プロセスで最後まで再生する。個人の録音がない場合は同意を得た録音を使い、最初の停止語の後の弱い物音を残す。
- 小声モード、100ミリ秒供給、無音終了2500ミリ秒。自動録音とウェイクワード必須の2条件で実行する。後者は `noWakeWord` を省き `earlyWakeMs` を300にする。修正前のウェイクワード必須の試験では初回だけ停止語で終了し、残りは無音終了した。
- どの回も `cut StandaloneStop` と `phase ended` で終了し、再生が最後まで完了すること。最後の本文に停止語が残らないこと。現行の再生機能では本文を確認できるのは最終回のみ。保存録音は圧縮済みで、マイクのHAL判定は再現できない。
- `tests/macos/StopWord/main.swift` の `checkFluctuatingRoom` は、実測した音量変動と新たな声による取り消しの両方を検査する。以下の単発音の全探索とは別に実行する。

## 探索範囲と反例

`main.swift` は実装の有限入力全探索。Swiftの判定を別モデルに写さず、実際の `Segmenter` と `StopWordCheck` を呼ぶ。6秒の入力後、3秒窓の語末を固定。小声モードでしきい値は約0.0003。語末後30ミリ秒で検査開始、60ミリ秒で候補成立（Sileroの維持ありでは120ミリ秒以降）。以降を直積で探索する。

- 「ストップ」「ed」、400 Hzの正弦波1フレーム、16ビット整数ピーク0〜46。
- 語末後60〜240ミリ秒の30ミリ秒刻みで混入。Sileroが発話を維持する場合（`Segmenter.sileroSustained`）としない場合の両方。停止候補の表示より前の物音は性質の前提外なので除く。各試行の再認識遅延は30、60、90ミリ秒のいずれかで固定。フレーム処理後に結果を渡す。
- 音声再開なし。Sileroは語末前0.9、以降32ミリ秒窓ごとに0.02を仮定。HAL・再生音・送信先指定なし。物音後270ミリ秒は長い録音で要求する250ミリ秒を30ミリ秒単位に切り上げた観測境界。画面の表示期限とは別。
- 最初の反例だけを語とピークごとに表示する。修正前はピーク17、開始60ミリ秒、再認識待ち30ミリ秒のとき、音量上昇で `resumeSpeech` が候補を消し、`receive` が再開前の語末を棄却した。修正後もこの条件を探索に含める。

検査対象は停止位置が得られるまで。語末の長さがゼロの認識結果（90ms以上の無音が続けば受理）と代替候補は入力に含めない。前者は `tests/macos/StopWord/main.swift` の `checkDetectorBoundary` が検査する。実音の認識精度、実際の言い直し、連続騒音、再生音、非同期処理の全順序、閉じた発話の処理、画面描画、本文送信は保証しない。連続音で候補が残り続ける事例は別検証。誤停止は既存の `sh tests/macos/StopWord/run.sh` でも確認する。

## 同期記録

同期コミット `f608a01`。`dictation.stopHold` で停止を取り消せる録音は `StopWordCheck` を使わないので対象外（[verify-stop-word](../verify-stop-word/SKILL.md) の `StopHold`）。対象は `Sources/voice-switch/` 以下。

- `Segmenter.swift` の `threshold`、`isSpeech`、`push`（`sileroHold` を含む）、`stopWindow`。窓は長い発話の末尾に限定。
- `Transcript.swift` の `stopWordStart` と `stopWordIndex`、`StopWordDetector.swift` の `TranscriptStopWordDetector.detect`（一致の判定）、`MacDictationSession.swift` の `StopWordMatch.init`、`StopWordCheck` の `shouldProbe/start/receive/sileroTail/possibleTransient/observeFrame/resumeSpeech/noteSilero/shouldPreview/cut/mayBeResuming`。
- 呼び出し順の照合先は `MacApp.swift` の `finishStop`、`stopCheck.take`、`onset`、`stopCheck.submit`。音声判定の照合先は `SpeechGate.swift` の `SileroStream.push`。この2ファイルは直接コンパイル対象外。

変更後は同期コミットとの差分で、音量と声の扱い、判定順、結果受領時刻、窓の基準、代替経路を確認する。実際に到達不能な反例なら入力生成を直し、到達可能なら製品側の問題として報告する。仕様変更時は利用者が守りたい性質を再確認し、壊し版と実機の再検証後に限り同期コミットを更新する。未同期の変更には /maintain-formal-verification-skill を使う。
