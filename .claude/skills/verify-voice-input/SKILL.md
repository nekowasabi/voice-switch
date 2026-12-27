---
name: verify-voice-input
description: VoiceSwitch の macOS 版で小声の検出、Superwhisper の整文による入力欠落、曖昧な依頼の自動送信を調べる。音声区間・入力選択・依頼分類を変える前後に使う。
---

# 音声入力と依頼を検証する

最初に実行ファイルで症状を再現する。分類役の返答を固定し、誰にも依頼せず、実際の送り先を一時ファイルに限定する。

## Launch と Doctor

macOS のリポジトリのルートで実行する。日本語の Apple Speech と Kyoko が必要。ビルドには SwiftPM の依存物を用意しておく。Python は 3.11 以上（macOS 付属の 3.9 では動かないので、`mise exec -- sh "$v/verify.sh" doctor` のように付ける）。モデル検査には everystate を使う。見つからないときは Java と絶対パスの `TLA2TOOLS_JAR` を使う。

```sh
v=.claude/skills/verify-voice-input
make build
sh "$v/verify.sh" doctor
```

`doctor` は必要なコマンド、集計スクリプトを読み込める Python、実行ファイルを確認し、現在のコミットを出す。実行可能かは次の `full` で、明確な依頼が隔離先に一度届くことまで確認する。

## Run

1. 初回と PR 前は `sh "$v/verify.sh" full` を使う。[機能マップ](features/README.md)の全経路を通す。実機試験の後でモデルを検査する。実装前の失敗も終了コードに残す。
2. 変更ごとに `sh "$v/verify.sh" quick` でビルド、実際の入力選択、モデルを検査する。音声と依頼の再測定は含まない。
3. 依頼のモデルは `sh "$v/verify.sh" model`、録音の特定・整文・履歴のモデルは `sh "$v/preserve.sh"` で確認する。`CHECK_FULL=1 sh tests/check.sh` でも両方を実行する。
4. PR 前は、作業ツリーの一時コピーで `TriageClassifier.decide` の種類なしを `action:self_task` に変える。`full` の `no-kind` が送信を検出することを確かめる。次に原本で同じ条件を復元する。整文では `SuperwhisperRun.init` が常に原文を選ぶコピーで `quick` の翻訳・匿名化が失敗することを確認する。

## 依頼のモデル

`OnlyClearTask` は固定例のうち明確な依頼だけを自動送信できるという規則。違反すると、下書きか自分の作業か曖昧な発話が、本人の操作なしで送られる。`UnsureIntentAsks` は、依頼かどうか迷う発話を一覧へ流さず確認待ちに残すという規則（f245827 で一覧から変わった）。違反すると、頼んだつもりの依頼に誰も気づかない。

[AutoRoute.tla](AutoRoute.tla) は [routes.py](routes.py) と同じ判定を百分率で表す。初回の自動録音、軽い `self_task` だけを設定、猶予 0 秒、送信成功に限定する。残りの種類は 5%、画面への指示とメモの確率は 0%。再起動、再試行、本人操作、重い送り先は [既存モデル](../verify-triage-execution/SKILL.md) を参照する。

- `Classify` は `TriageClassifier.decide` と `resolveDominantKind`、`resolveBestKindWhenUnjudged` を経た `TriageService.classify` の保存結果。軽い送り先でも `hasCompetingUnsureAnswer` が真なら確定せず確認に回す。
- `python3 tests/triage_service_cases.py` は旧版が保存した競合行の復元、本人が送り先を選んだときの送信、選択と訂正のラベルを検証する。さらに「自分の作業」と「下書き」に軽い送り先を設定し、境界付近の整数の得点から求めた期待値を実際の送り先とオフライン評価に照らす。`CHECK_FULL=1 python3 tests/triage_service_cases.py` で両者が 0～100 点を取る全組み合わせを検証する。
- `OnlyClearTask` は固定例だけを対象とする。全得点の試験は単独で優勢な種類の救済と、複数の種類から明確な首位を採用する場合も含む。実際の発話の正解率は測らない。
- `python3 tests/test_triage_gate.py` は合成したラベルと回答で、未取得の行を正解に含めず、通常の集計としきい値の比較が同じ行を数えることを確認する。
- `Expire`、`Start`、`Run` は `TriageExecution.rowTransition` の `graceExpire`、`start`、`run`。配送後の保存は範囲外。
- 結果は毎回 /statechart で読み、[view.mjs](view.mjs) を使う。違反時は同じ得点の `proposals.jsonl` の段階と `sent.txt` を照合する。実物が送らなければモデルとのずれを調べる。得点や規則を緩めない。

## 判定の読み取りと再起動

[AnswerReview.tla](AnswerReview.tla) の `OnlyTrustedAutomatic` は、不正な回答や、送り先の変更で確認に回した依頼を本人の操作なしに送信・メモ保存しないという規則。破ると誤った宛先に発話が届く。

- `Read` は `TriageClassifier.complete` を通る応答、`TriageFiles.cached` のキャッシュ、`TriageService.start` の保存行を扱う。表の 7 問は正常とし、残り 2 問を百分率で与える。キャッシュを使えないときの再判定は画面への話に固定する。
- `Changed` と `Restart` は、猶予中に送り先を変更して起動し、元に戻してもう一度起動する場合。保存する段階を `pending` に戻したコピーでは、2 回目の起動で猶予が復活し誤送信する。保存失敗と配送失敗はこのモデルの範囲外。
- `sh "$v/verify.sh" model` で検査する。/statechart では [answer-view.mjs](answer-view.mjs) を使う。`python3 tests/triage_service_cases.py` と `python3 tests/test_journal_triage_cache_gates.py` で応答・キャッシュ・復元と本人の再選択を照合する。

## 初回確認率の集計

初回確認率と送信開始の集計の同期コミットは `a617ef9455deab35887e36999755519ce70d705b`。

[ProposalCounts.tla](ProposalCounts.tla) の `FirstDecision` は、同じ発話に行が増えても最初の判定を維持し、自動候補から確認待ちに移った発話を一度だけ数える規則。最後の行で上書きすると、送信中や完了になった依頼が分母から消える。

- `Read` は `scripts/triage_gate_eval.py` の `_proposals` に対応する。モデルの範囲は [集計試験](../../../tests/test_triage_coverage.py) の固定した追記順。破損行・ラベルの有無・出力に識別子を含めないことは `python3 tests/test_triage_coverage.py` で確認する。
- `sh "$v/verify.sh" model` で検査し、/statechart では [counts-view.mjs](counts-view.mjs) を使う。コピーで `IF first[id] = "none"` を `IF TRUE` に変えると、送信中を記録したときに規則が破れる。
- `full` の `evidence=` の値を `out` として、`python3 scripts/triage_gate_eval.py --proposals "$out/triage/clear/home/Library/Application Support/voice-switch/proposals.jsonl"` を実行する。完了後でも初回の自動候補は 1 件、初回確認率は 0、ラベルと正答率は `null` になる。

## 送信開始の集計

[SendStarts.tla](SendStarts.tla) の `EachStartOnce` は、送信を開始した試行だけを開始契機ごとに一度ずつ数える規則。再起動後の手動完了まで数えると、本人が送信を開始した回数を過大に見積もる。

1. 初回と PR 前は `make build` と `sh "$v/verify.sh" doctor` の後、`python3 -B "$v/routes.py" "$(mktemp -d)/triage"` を実行する。分類の回答と猶予が同じでも、`clear` は `timer`、`send-now` は `manual` のみを数える。違反したら `proposals.jsonl` の `executing` 行の `sendTrigger` と `sent.txt` を照合する。
2. 変更ごとに `sh "$v/verify.sh" model` と `python3 tests/test_triage_coverage.py` を実行する。/statechart では [starts-view.mjs](starts-view.mjs) を使う。発話 1 件、やり直し 1 回まで。書き込み成功を仮定し、送信の成否や正解率は測らない。旧版や不明な値は集計試験で確認する。
3. PR 前に `python3 tests/triage_service_cases.py` で復元、手動完了、やり直し、送り先変更後のタイマーと手動送信を確認する。コピーで `Start` の条件を `event # "sendNow"` に変えると、タイマー満了、失敗、やり直しの順で手動開始を取りこぼす。実装のコピーでもやり直しをタイマー扱いに変え、この試験が失敗することを確かめる。

`Expire`、`Send`、`Retry` は `TriageExecution.rowTransition` が受理した操作から `TriageService.apply` の同期的な送信中の記録まで。`Persist` は `TriageFiles.append` と `scripts/triage_gate_eval.py` の `_proposals` に対応する。`Restart` は `TriageService.start` の成否不明への復元。`Finish` は送信成功と [送ったことにする] の両方を含む。

## Evidence と Cleanup

`evidence=` に示す一時ディレクトリに各試験のログ、合成 WAV、録音の見本、隔離した送信記録が残る。長期保存時は作成済みの保存先を `TMPDIR` に指定する。実行ごとに新しいディレクトリを作る。常駐アプリを起動しない。子プロセスは終了し、証拠は残す。個人の設定や認証情報を試験へ持ち込まない。

個別に実行する場合は `verify.sh` と同じ隔離環境で `python3 -B "$v/routes.py" "$out/triage"` と `python3 -B "$v/audio.py" "$out/audio"` を使う。各出力先は未作成とする。

## 同期

依頼の同期コミットは `e9798e9`、音声と履歴は `ca1e762aaa39d8d45d09e6a61e843de6809b03cc`、録音の選択（`Recording.tla` と `awaitResult`）は `494bfd8`。[対象ファイルと関数](covers.txt) の変更時は実物とモデルの対応を確かめた後だけ更新する。機能マップは /maintain-verification-skill、モデルは /maintain-formal-verification-skill で見直す。

このうち[整文が空で確定したときの原文の案内と、前の処理中に次の入力を送れなかったときの再発話案内](features/text.md)は `1ca29f27fceceaaf2b0d96a7d5ce85c6bd2ceb77` に同期。両方とも `sh "$v/preserve.sh"` で検査し、/statechart で読む。
