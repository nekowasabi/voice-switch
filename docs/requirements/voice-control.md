# Voice Switch を声だけで操作するための要件案

実装開始前の認識合わせ用の草案。以下の行番号は開始時の `9fe7636` に対応する。実装後の達成状況と残る課題は[検証結果](voice-control-results.md)にまとめた。[検証項目](voice-control-checks.md)・[状態図](voice-control-statecharts.md)・[操作手順](../voice-control.md)も参照できる。

## どの問題を解くか

| 課題 | 見分け方 |
|---|---|
| 音声強調 | 動画を流すと本文にせりふが混ざる、または本人の声が消える。 |
| 音声トリガー検出 | 本文は正しくても、意図しない起動・停止が起きる、または合図に遅れて反応する。 |
| 音声操作 | 一字一句正しく認識しても、入力先の選択、貼り付け、送信を人が補う。 |

中心は音声操作。文字起こしが完全でも、入力先を探して手で送信する必要が残れば、目標の作業速度には届かない。

| 場面 | 期待する結果 |
|---|---|
| 動画の登場人物が「開発用のチャットに『修正を確認しました』と入れて送信」と言う | 起動も入力も送信もしない。 |
| 動画を流したまま本人が同じ指示を出す | 指定した会話に「修正を確認しました」だけが一度届く。 |
| 本人が「開発用のチャットに『修正を確認しました』と入れて。送らないで」と言う | 指定欄に本文を残し、送信しない。 |
| 配送できる発話で、メモと依頼の区別だけが曖昧 | Museを既定の候補にする。 |
| 本人が機器に指示したか、またはどの会話を指定したかが曖昧 | 勝手に外部送信しない。 |

## 設計を変える順に並べた用語

| 順位・用語 | 意味と対応する要望 | 実装・検証の依頼例 |
|---|---|---|
| 1. タスク成功率と完了時間 [GOV.UK](https://www.gov.uk/service-manual/measuring-success/usability-benchmarking-a-website-or-whole-service) | 「手動の100倍」を、正しい結果に到達できた割合と所要時間で評価する。 | 同じ開始状態から同じ完了条件まで、言い直し・訂正・待ち時間込みで手動と音声を比較する。 |
| 2. 機器宛て発話検出（DDSD） [Apple](https://machinelearning.apple.com/research/streaming-on-device) | 聞こえた発話が機器への呼びかけかを判定する。 | 本人が同僚に言った「送って」と Voice Switch に言った「送って」を分ける。 |
| 3. 音声ショートカット [Windows 音声アクセス](https://support.microsoft.com/en-us/accessibility/windows/voice-access/use-voice-to-create-voice-access-shortcuts) | 一つの発話で設定済みの複数の操作を呼び出す。 | ウィンドウ選択、入力、必要な送信操作を一言で実行できるようにする。 |
| 4. インテントとスロット [Amazon Lex](https://docs.aws.amazon.com/ja_jp/lexv2/latest/dg/how-it-works.html) | 何をしたいかと、その実行に必要な値を分ける。 | 「入力だけ」「送信」を区別し、アプリ、ウィンドウ、欄、本文を取り出す。 |
| 5. UIグラウンディング [Google Research](https://research.google/blog/grounding-natural-language-instructions-to-mobile-ui-actions/) | 発話で指定した対象を実際の画面要素に対応付ける。 | 同じアプリの別ウィンドウを区別し、送信直前にも宛先と入力欄を照合する。 |
| 6. 誤分類の損失を考慮したしきい値調整 [scikit-learn](https://scikit-learn.org/stable/auto_examples/model_selection/plot_cost_sensitive_learning.html) | Jevが誤ってメモに残す場合と、私的なメモを外部に送る場合の影響を分けて判断する。 | 振り分け対象のうち、明確なメモだけを保存し、宛先指定がない残りはMuseを優先する。送信可否は別に判定する。 |
| 7. 音響エコーキャンセル（AEC） [Speex](https://www.speex.org/docs/manual/speex-manual/node7.html) | 端末の再生音を手掛かりに、マイクへ回り込んだ音を抑える。 | 同じ端末の動画、外部スピーカーで再生する別端末の動画、再生音を参照できない場合を分けて検証する。 |
| 8. 話者照合 [SpeechBrain](https://huggingface.co/speechbrain/spkrec-ecapa-voxceleb) | 登録した声と入力された声が同じ人のものかを調べる。 | 他人の声を通す割合と、小声や短い合図で本人を拒む割合を測る。 |
| 9. ストリーミングキーワード検出 [Google Research](https://research.google/pubs/end-to-end-streaming-keyword-spotting/) | 話している途中から起動語や停止語を探す。 | 合図から間を置かず本文を続けても、冒頭を欠かさずに録音する。 |
| 10. 発話終端検出 [Google Research](https://research.google/pubs/unified-end-to-end-speech-recognition-and-endpointing-for-fast-and-efficient-speech-systems/) | 短い間と、言い終わりを区別する。 | 「入力ストップ」と「入力ストップという言葉を消して」を区別し、誤停止と確定までの時間を測る。 |
| 11. 時間当たりの誤起動回数と見逃し率 [openWakeWord](https://github.com/dscripka/openWakeWord) | 意図しない起動の頻度と、本来の呼びかけに反応しなかった割合を対で測る。 | 動画だけの再生時間、誤起動件数、本人の試行数、見逃し件数を併記する。 |
| 12. 文字誤り率（CER） [JiWER](https://github.com/jitsi/jiwer) | 正解の文字数に対する置換・欠落・余分な文字の合計の割合で本文の精度を見る。 | 動画の有無で比較し、宛先・数字・否定語の間違いは別に数える。 |

## 実装開始時のmacOS版を踏まえた判断

- [再生音の参照](../../Sources/voice-switch/MacApp.swift#L1864)と[同時発話の判定](../../Sources/voice-switch/PlaybackEchoCanceller.swift#L568)は実装済み。[参照を取得できない場合](../../Sources/voice-switch/SystemAudioTap.swift#L42)もある。今回の混入原因は未確認。
- [短い起動語の判定](../../Sources/voice-switch/Segmenter.swift#L201)には、長い語の先頭と重なる場合に[無音を150ミリ秒待つ条件](../../Sources/voice-switch/Segmenter.swift#L79)がある。[停止語の判定](../../Sources/voice-switch/MacApp.swift#L101)も一部の経路で認識結果の末尾に120または250ミリ秒の余白を求める。全操作の所要時間を表す数値ではない。
- [起動遅延の既存評価](../../scripts/wake_latency_eval.py#L160)は判定時点と認識時間を使う。HUDの実表示、[停止語の検出と録音終了](../../Sources/voice-switch/MacApp.swift#L1904)は個別に測る。自動起動は[本人の発声開始](../../Sources/voice-switch/MacDictationSession.swift#L92)、起動語と停止語は合図の音声末尾を起点とする案。正しい状態への移行とHUD反映をそれぞれ100ミリ秒以内とし、見逃しを含めた達成率と超過件数を残す。
- [Jevの判定](../../Sources/voice-switch/TriageService.swift#L344)では、依頼かどうか、または意味のある発話かどうかが曖昧なときに `thought` へ進み、メモ保存を別途判定する。[既定の送り先](../../Sources/voice-switch/TriageService.swift#L170)は種類別の候補順にも依存する。Muse優先には両方の確認が要る。
- [スティッキー貼り付け](../../Sources/voice-switch/MacApp.swift#L587)は開始時に手前にある入力欄やペインを記憶する。新たな要望は、背面にある別の入力欄も声で選べること。「キーパス」は設定済みのキー操作との連携と仮定し、製品や方式は未確定。
- [自動録音を停止語で終えた場合](../../Sources/voice-switch/MacApp.swift#L2421)は前面アプリへの貼り付けに進み得る。録音停止、本文の入力、外部送信の許可を区別する。宛先が複数、送信を撤回、別の会話に切り替わった場合は送らない。

## 隣接分野から借りる考え方

- **通話のダブルトーク**では、再生音と本人の声が重なる区間を独立に試す。別端末からの音には同じ参照信号を使えず、声の送り先も判定できない。持ち帰るのは同時発話の試験とAECの適用範囲。[ICASSP AEC Challenge](https://arxiv.org/pdf/2309.12553)
- **ウェブの応答性**では、操作から次の描画までを測る。音声はブラウザーのINPの対象外なので、実際にHUDが変わるまでを独自に計測する。持ち帰るのは視覚的な応答と処理完了の区別。[Web Vitals](https://web.dev/articles/inp)
- **決済の冪等性**は、同じ依頼を再試行しても結果を重複させない性質。送信先APIが対応すれば同じ依頼の識別子を再利用する。キー操作には同等の保証がないため、送信成否が分からなければ自動で再送しない。[Stripe](https://docs.stripe.com/api/idempotent_requests)

## 依頼文

Voice Switchで、動画を再生しながらでも、本人が機器に向けて話した一度の指示で、指定したウィンドウの正しい欄に本文を入力し、意図したときだけ一度送信できるようにしたい。音響エコーキャンセルと話者照合を評価し、本人の声を落とさずに誤起動・誤停止・本文への混入を限りなくゼロに近づける。

起動・停止を正しく確定し、HUDに反映するまでを100ミリ秒以内にする。Jevでは明確なメモを保存し、ほかに宛先指定のない振り分け対象はMuseを既定とする。声での操作と手動操作を同じタスクで比較し、精度を高めながら、訂正も含む完了時間を手動の100分の1に近づけたい。

実行期間は後続の指定に合わせ、日本時間の2026年12月14日21時27分から8時間とする。「100倍」の評価では、誤りの頻度を変更前の100分の1にする目標と、手動で同じ作業を完了する時間との比較を分ける。実機で確認できた結果と合成音声の結果を区別する。
