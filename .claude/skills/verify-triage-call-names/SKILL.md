---
name: verify-triage-call-names
description: macOS 版 VoiceSwitch の依頼で、callNames を追加したときや初回判定、表示、猶予、候補切替を変更したときに、指名と送信先が一致するか検査する。
---

# 呼びかけで選んだ送り先の検証

## 起動と事前確認

最初に実物で[呼びかけ](features/call-names.md)を再現する。macOS のリポジトリ直下で実行する。Python 3.11 以上と Swift が必要。既存のアプリや設定は使わない。

```sh
swift build -c release
test -x .build/release/voice-switch && test -s Resources/triage_questions.json
out=$(mktemp -d)
HOME="$out" VS_VERIFY_ROOT="$out" VS_BIN="$PWD/.build/release/voice-switch" \
  python3 .claude/skills/verify-voice-switch-mac/triage.py call-names
```

`--simulate - --triage-fixture` が固定の文字列と回答を読み、候補別のファイルに書く。実機で音声を取らず、外部 API や実際の送り先も使わない。各回の作業場所は分ける。終了時にプロセスは残らない。`$out/evidence` に残る入力、ログ、保存行、送信ファイルで合否を判断する。本文がログに出たら失敗。

## 検査

変更ごとに次を実行する。サービス試験は同じ Swift の処理を使い、Jev の応答は `URLProtocol`、送信は記録用の関数に置き換える。終了時に試験用ホームを片付ける。

```sh
sh tests/macos/ConfigUnknownKeys/run.sh
python3 tests/triage_service_cases.py
sh .claude/skills/verify-triage-call-names/check.sh
```

`everystate` 0.4.6 で確認。結果は毎回 `/statechart` で読む。表示にはこのスキルの `view.mjs` を指定する。規則違反は実際の操作に置き換えて再現する。再現しない場合は、実装とモデルの手順の違いを先に調べる。

PR 前に上の実物検査と `sh tests/check.sh` を実行する。次に一時コピーで `TriageExecution.rowTransition` の初回候補だけを先頭に固定する。指名の試験で `stage executing` のまま送信できずに失敗し、元のソースでは成功することを確かめる。

```sh
copy=$(mktemp -d)
cp Sources/voice-switch/*.swift "$copy/"
sed -i '' 's/{ next.row.routeIndex = index }/{ next.row.routeIndex = 0 }/' "$copy/TriageExecution.swift"
TRIAGE_SOURCES="$copy" python3 tests/triage_service_cases.py
python3 tests/triage_service_cases.py
```

## 規則と範囲

`ConsistentDestination` は、指名または手動選択した候補が表示、保存、重い送り先の確認、送信で一致することを求める。食い違うと別の相手に依頼文が届く。種類が明確な依頼一つ、候補二つ、重い候補は最大一つ。無指名の依頼は登録済みのMuseを優先し、Museがなければ先頭を使う。曖昧な指名や候補にない指名は確認待ち。手動切替は何度でも可能。確認待ちからの手動送信、再起動、実時間はモデルの対象外。名前の判読と回答値はサービス試験で扱い、音声認識と実際の Jev の正答率は測らない。

- `Classify` は `TriageService.classify` の選択・追加確認・保存と `TriageExecution.rowTransition` の初回判定。
- `SwitchDestination` は `TriageService.switchDestination` と同じ名前のイベント。
- `GraceExpire` は `TriageService.armTimer` から `execute` が送信を開始するまで。
- `Config.swift` の `TriageSettings.Route` と、`TriagePanel.render` が使う `routeName` は Swift 試験で照合する。

照合元は `988b56a`。指名が無くても、文中で Muse 以外に頼んでいれば（`asksAnotherRecipient`）候補を選ばず確認待ちにする。`TriageService.initialRouteIndex` で選んだ候補が `Selected` に対応する。助詞を伴う文の `requestsAction` と取り消しの `withdrawn` は `tests/triage_service/main.swift` の `checkCallNames` が検査する。変更時は対応箇所と検査を照合してから記録を更新する。
