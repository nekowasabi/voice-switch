# Superwhisper の整文

## Sub-features

否定、数字、複数の依頼、禁止、条件の欠落と、話していない依頼の追加を検出する。

## How to get to it (user POV)

通常ウェイクと自動録音で使う整文専用モードの表示名を `dictation.preserveTranscriptModeNames` に配列で設定する。「承認された場合だけ公開して」と話したとき、VoiceSwitch の履歴と送信内容に条件が残るかを確認する。

## Driving it with awaitResult

`quick` の [main.swift](../main.swift) が[共通の例](../../../../tests/parity/fixtures/superwhisper_result.json)から同じ録音の `meta.json` に `modeName`、`result` と `llmResult` を書き、実際の `awaitResult` を呼ぶ。未設定時と空の配列では従来の結果を返す。「整文」と「自動整文」を指定し、それぞれ数字が変わったときに原文を保持することを確認する。空白だけの表示名や不明なモードは保護対象に含めない。句読点の修正、翻訳、匿名化の例では変換後の文を保ち、通知に本文を含めない。

`sh tests/macos/SuperwhisperResult/run.sh` で途中の書き込み、別録音、匿名化後の空文字を確認する。`dotnet run --project dotnet/VoiceSwitch.Windows.Tests -c Release -- --only "superwhisper result"` で Windows 版の共通例と、受け渡し後の履歴と送信内容を確認する。

## Gotchas

起点の戻り値は履歴と配送で共用される。ここではその値を検査する。翻訳・匿名化の例は合成した文の組で、実際のモード切替や外部貼り付けは含まない。履歴と配送を分ける場合は、原文の保持と配送内容を別々に観測する。

## ウェイク入力で保護した原文を回収する

通常のウェイク入力で整文の変更を検出したら、下線付きチェックを確認する。履歴を開き、原文の行を選ぶ。別の発話が先頭に増えても、選択した行の本文だけをコピーできる。行を消去した後はその本文を取得できない。Superwhisper がすでに貼り付けた可能性があるため、VoiceSwitch は追加で貼り付けない。

共通例の `empty-final` では、整文専用モードで原文があり、`llmResult` が空文字列で `languageModelProcessingTime` が正の数なら、原文を案内する。両 OS の録音試験では、整文しない入力、整文の欄がない入力、処理時間がゼロまたは数値以外の入力にはこの案内が付かないことを確認する。

`quick` と Windows の上記試験で、通常の整文、未設定、翻訳、匿名化のときに保護の印がつかないことを確認する。`sh tests/macos/PaneTriage/run.sh` と Windows の上記試験は、ペインへの送信と履歴の状態を照合する。ペインに送れなかった場合も再送しない。OS の画面、クリップボード、実際の Superwhisper は代替試験の範囲外。

`preserve.sh` は [Recovery.tla](../Recovery.tla) も検査する。/statechart と [recovery-view.mjs](../recovery-view.mjs) で読む。`SelectedOriginal` は、保護した原文を案内し、その行を選択した時点で残っている場合だけその原文を取り出す規則。別の発話の本文を誤ってコピーするのを防ぐ。

`Record` は通常のウェイク入力での `DictationHistory.add` と `Add`、`Clear` は履歴の消去、`Another` は別の発話の追加、`Select` は履歴の行の ID による `select` と `Select`。保護の判定後の一つの発話と後続の一行までを扱う。表示の更新間隔、コピー先への書き込み、外部アプリの動作は含めない。一時コピーで `Select` の `copy'` を `IF newer THEN "other" ELSE IF cleared THEN "none" ELSE "original"` に変えると反例が出る。実装でも行の ID を無視して先頭の行を選ぶ壊し版で確認する。

`Offer` は `awaitResult` と `FindResult` が原文の保持を通知する条件。対象モードで整文が変わった場合と空で確定した場合を扱う。受け渡し前の録音判定は `Recording.tla` の範囲。一時コピーで `Offer` の `"empty-final"` を外すと、空の整文が確定しても回収の案内が出ない反例になる。

## 前の処理中に次の発話を終えた場合

通常のウェイク入力を二回続け、先の処理が続いているうちに次の発話を終える。次の録音は保存も再送もせず、Mac のメニューバー、Windows のトレイ通知で再発話を案内する。前の録音の完了表示とは分ける。

`sh tests/macos/HudView/run.sh` はメニューバーの表示と読み上げ用の文を確認する。`dotnet run --project dotnet/VoiceSwitch.Windows.Tests -c Release -- --only "runtime reports a dropped dictation"` は合成した二つの録音で案内が一度届き、先の録音だけが成功することを確認する。

`preserve.sh` で [Busy.tla](../Busy.tla) を検査し、/statechart と [busy-view.mjs](../busy-view.mjs) で読む。`OnlyDroppedInput` は、通常の明示入力を送れなかった案内を前の入力の完了時に消さないという規則。`Reject` は Mac の `Listener.submit` と Windows の `WindowsDictationRuntime.Submit` の処理中の分岐。`Show` はメニューバーとトレイへの通知、`Complete` は先行する入力の完了、`Expire` は案内の終了。入力二つを対象に、表示前後の完了順を調べる。OS が表示を抑える場合と表示時間は対象外。`Complete` で `shown` を偽にすると、先の入力が成功した瞬間に案内が消える反例が出る。

## 辞書置換で文の一部を落とさない

`dictation.transcriptReplacements` に登録した語は、指定モードの原文から整文への一方向だけに使う。共通例では複数の置換とその前後を確かめる。辞書にない部分が欠けたり、指示や記号が加わったりすれば原文を使う。

`sh .claude/skills/verify-voice-input/preserve.sh` で [Preserve.tla](../Preserve.tla) を検査し、/statechart と [preserve-view.mjs](../preserve-view.mjs) で読む。`WholeTranscript` は両方の末尾まで一致した場合だけ整文を使う規則。一方の末尾で打ち切ると、末尾に付け足された依頼が送信される。`Decide` の両端の条件を一時コピーで論理和に変えると反例が出る。実装では同じ変更が共通例の `invented-tail`、`lost-tail` で失敗することを確認する。

`Consume` は Swift の `changedTranscript` と C# の `ChangedTranscript` が同じ文字か辞書の一組を消費する操作、`Decide` は残りの有無の判定。モデルは文字と登録語を一単位ずつに分けた後の固定例を調べる。文字列の分割、空白、重なる語、モード判定は実装の試験で確認する。

## 録音を特定できないときと変換待ち

整文保護を有効にした状態で、新しい録音フォルダを二つ置く。片方の `meta.json` が書き込み途中または未作成でも、履歴にも送り先にも本文を渡さない。次に、一つの録音で匿名化中に現在のモードを変える。元の文字列が履歴やアクションに届かず、確定した匿名化結果だけが届くことを両OSの上記試験で確認する。

`preserve.sh` は [Recording.tla](../Recording.tla) も調べる。/statechart と [recording-view.mjs](../recording-view.mjs) で結果を読む。`SafeResult` は、録音が一つで保護対象と確認でき、要求したモードにも現在のモードにも変換待ちがない場合だけ、最初に書かれた原文を採用できるという規則。違反すると別の録音や匿名化前の情報を送ってしまう。

`Poll` は `awaitResult` と `FindResult` の一回の読み取り、`Finish` は `llmResult` が確定した後の読み取り。通常ウェイク用と自動録音用の二つの整文モード、二つ目のフォルダ、待機中の録音の入れ替わり、モードの切替、空の表示名、モード不明を扱う。時間切れ、書き込み順の全組み合わせ、外部アプリの動作はモデルの範囲外。一時コピーで `Ambiguous` を二つ目の読み取り成功時だけ真にするか、`Wait` を現在のモードだけで判定すると反例が出る。
