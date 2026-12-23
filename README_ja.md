# voice-switch

Voice Switch は、声で録音を始めたり、入力先を選んだりできるアプリです。「開発用のチャットに、修正を確認しましたと入れて送信」のように、登録したウィンドウの指定欄への入力と送信を一度の発話で指示できます。

[音声だけで入力・送信する手順](docs/voice-control.md) · [Macの設定例](config.example.macos-target.json) · [Windowsの設定例](config.example.windows-target.json) · [検証結果と制限](docs/requirements/voice-control-results.md) · [状態図](docs/requirements/voice-control-statecharts.md)

[English](README.md)

バンドル ID は `local.voice-switch`。`Info.plist` の `LSMinimumSystemVersion` は 26.0。

## インストール

`make install` はリリースビルドを `VoiceSwitch.app` にし、`local.voice-switch` としてアドホック署名し、`~/Applications` にコピーする。`~/.config/voice-switch/config.json` が無いときだけ `config.example.json` をそこへコピーし、アプリを開く。初回は Whisper のモデル（約 550 MB）も `~/Library/Application Support/voice-switch/models/` にダウンロードする。`make model` でモデルだけを取得できる。

`make uninstall` はアプリを終了してそのコピーを消す。`make logs` は `~/Library/Logs/voice-switch.log` を追う。

## 許可

マイクと、端末内の音声認識を求める。入力の録音中は、superwhisper の録音開始とキャンセルのショートカットを使うキーボードタップも入れる。これにはアクセシビリティが要る。許可されるまではログに `hotkey: Accessibility not granted yet` と出る。

## 設定

`$VOICE_SWITCH_CONFIG`。未設定なら `~/.config/voice-switch/config.json`。発話のあいだに更新時刻が変わっていれば読み直す。

`command` と `stopCommand` は `/bin/sh -c` で実行する。見本は `config.example.json`。

ウェイクワードは、その発話全体と一致する必要がある。見本は `音声入力`、`音声入る`、`おんせい`、`音声に入るよ`、`音声に入る`、`音声によって`。ロケールは `ja_JP`。

`dictation` が無いとき、ウェイクワード単体は `command` を実行する。見本のコマンドは `open -g superwhisper://record`。

`dictation` があるとき:

- ウェイクワード単体は入力を開始し、続きの音声を待つ。見本の待ちは `startTimeoutMs` の 3000。その前に無音なら取り消す。
- ウェイクワードで始まり、続きがある発話は、およそ `endSilenceMs` の無音（見本は 1200）、停止語、superwhisper の録音ショートカット、または `dictation.maxSeconds`（見本は 60）まで録音する。ウェイクワード部分の音声は切る。
- 通常の音声入力は録音を Superwhisper で開き、結果をペインの振り分けに渡します。処理中は前面アプリの復帰と文字起こし結果の確認を並行します。指定欄への入力を行う `target` は端末内で認識します。

`dictation.journalDir` は、履歴に入った発話のテキストを端末に残す。既定のディレクトリは macOS が `~/Library/Application Support/voice-switch/journal`、Windows が `%LOCALAPPDATA%\voice-switch\journal`。ディレクトリなら日ごとの `yyyy-MM-dd.jsonl`、パスが `.jsonl` で終われば単一ファイル。`~` と `%LOCALAPPDATA%` は `recordingsDir` と同じ展開。不正または書けないパスはログに `dictation journal:` と `using default` を残して既定のディレクトリへフォールバックする。ディレクトリは `0700`、ファイルは `0600`。削除は day（日）単位と entry（件）単位。閲覧 UI はない（no viewer）。音声は残さない。`dictation.journalTaskFile` は、外部の更新ツールが書き換える小さなタスクファイルへの任意のパスで、追記時に読んだタスクを `taskchute` に記録する。未設定や読めないとき、その行の `taskchute` は null になる。

`dictation.missCaptureDir`（macOS のみ、既定は未設定で何も残さない）を設定すると、ウェイクしなかった 3 秒以下の発話の音声を、そのフォルダに WAV で残す。書き起こしは `misses.jsonl` に 1 行ずつ（`at`、`wav`、`text`、`ms`）書く。WAV は新しい 300 本だけ残す。取りこぼしたウェイク語を、あとで認識器にかけ直して調べるための設定。

JSONL の各行には `id`、`timestamp`、`text`、`origin`、`endReason`、`recordingSeconds`、`schemaVersion`（1）、`focusApp`、`taskchute`、`delivery` が入る。`delivery` は追記時の予定先で、アプリへの貼り付けは `paste`、スティッキーで固定した入力欄は `sticky`、固定した tmux ペインは `pane`、ウェイクアクションは `action`、履歴に留める場合は `history`。追記後にペイン振り分けを行うなど、追記時に予定先が決まっていなければ `null` になる。旧行では `delivery` がないことがある。

`python3 scripts/journal_triage.py list YYYY-MM-DD` で、配送先が `history` または未定の発話を依頼・考え・未判定に分けて表示する。フィラーは件数だけ出す。既定は JSON で、`--format text` で読みやすい表示に切り替えられる。`--root` にはジャーナルのフォルダか単一の JSONL ファイルを指定できる。指定がなければ、設定済みの `dictation.journalDir` の親フォルダか既定のジャーナルを読む。フォルダの場合は、直下と 1 段下の端末フォルダから日付に対応するファイルを読む。ドットで始まるフォルダは読み飛ばす。ジャーナルは読み取り専用。

`TYPESAFE_API_KEY` または `JEV_API_KEY` があれば、保存済みの答えがない発話は自動録音も含めて 1 件ずつ Jev に送る。状態には本文、録音の開始方法、アプリ名、タスク名、発話時刻、同じ端末で発話の前 60 秒以内にある一覧対象の発話を最大 2 件含める。`--no-context` を指定すると本文と録音の開始方法だけを送る。答えは `~/Library/Caches/voice-switch/triage/<端末>/<日>.jsonl` に保存し、問いの文面が同じあいだは再利用する。通信失敗や不正な答えは `unjudged:error` になる。キーがない場合や `--no-jev` の場合は、`タスク:`、`調査:`、`下書き:`、`エージェント:` などの目印が 1 種類だけあれば対応する依頼を返す。目印がゼロか複数なら `unjudged:no-jev` になる。

`review [YYYY-MM-DD]` は見直す順に発話を表示する。`label <id> <行き先>` で正解をジャーナルのルートにある `.triage/labels/<端末>-cli.jsonl` に記録する。行き先は `thought`、`filler`、`unjudged:<段>`、または `action:self_task`、`action:look_up`、`action:write_text`、`action:computer_change` のうち一つ以上を指定できる。`eval` はラベルに保存した答えを採点し、`.triage/reports/` に結果を残す。`tune` は保存した答えからしきい値の案を探し、`--apply` を指定すると採用条件を満たした案を `.triage/thresholds.json` に保存する。確率の既定の帯は 0.3 以下が「いいえ」、0.7 以上が「はい」。

`stopWords` を単体で言うと、進行中の入力を終える。代わりに `skipWhileMicInUseBy` のアプリがマイクを使っているときは、同じ語で `stopCommand` を実行する。見本の語は `入力ストップ`。`stopWords` を書かないときは locale ごとの既定が入る。`ja-JP`（`locale` 省略時も）は `入力ストップ`、`en-US` は `stop dictation`、それ以外の locale は既定なし。自分で書いた値は `[]` も含めて上書きしない。停止ワードは、その locale の言葉で、本文に出にくい言葉を選ぶ。（macOS の既定は Mac 未検証。）見本の `stopCommand` は同じ superwhisper の録音 URL で、録音はトグルする。

Windows では、本文のあとに続けた停止語を dictation が吸い込むことがある。`dictation.dedicatedStopRecognizer`（Windows だけ。見本は false）を true にすると、同じ PCM を停止語だけの別の SAPI 認識器に渡し、通常の経路が単独の停止を見つけなかったとき、その手前で入力を終える。人の声と打鍵音は未測定なので見本は false。Mac はこのキーを読んでも使わない。測定と実装は [docs/stop-word-recognizer.md](docs/stop-word-recognizer.md)。

`skipWhileMicInUseBy` のアプリがマイクを開いているあいだ、ウェイクワードは無視する。前面アプリのバンドル ID が `dictation.excludeBundleIDs` にあるときは入力しない。

`dictation.superwhisperMode` には自動貼り付けを無効にした Superwhisper のモード名かキーを指定します。URLとコマンドのアクションは個別の `superwhisperMode`、共通設定、現在のモードの順に選びます。自動貼り付けが無効だと確認できない場合はアクションを実行せず、端末内で文字起こしできた本文を履歴に残します。通常のウェイク入力では貼り付けを Superwhisper に任せます。

`dictation.echoCancellation` は省略時も有効です。Macでは再生音とマイク音を対応付け、回り込みと判定した区間を録音と操作判定の両方で無音にします。動画再生中の起動語と停止語にも、同じ発話内の声の裏付けを求めます。Windowsでは通信向けの音声入力を使います。外部スピーカーなど参照を取得できない音源や強い反響がある環境では、誤反応と小声の取りこぼしが残り得ます。

macOS では、発声を検知すると灰色の波形が出ます。起動語や開始キーを受け取ると白いマイクか指定先のアイコンに変わり、本文を待ちます。赤い点は明示的な録音、青い点は自動録音の確認を表します。橙色の四角は停止候補です。本文が続くと録音表示に戻り、停止が確定したときに終了を知らせます。

整文で「15部」が「5部」に変わったときに原文を使うには、Mac と Windows の `dictation` に `"preserveTranscriptModeNames": ["整文", "自動整文"]` を追加する。通常ウェイクと自動録音で使う Superwhisper の整文専用モードの表示名を列挙する。保護したいモードが一つなら、その名前だけでよい。空文字と空白だけの項目は無視する。未設定、`null`、有効な名前のない配列では従来どおり。モードの切り替えには `superwhisperMode` を使う。

録音の `meta.json` にある `modeName` が指定した表示名のいずれかと完全に一致したときだけ、同じ録音の `result` と `llmResult` を比べる。「、」「。」、前後の空白、冒頭の「えーと」「ええと」の削除と、登録した表記変更だけを許す。ほかに違いがあれば、VoiceSwitch の履歴と送信に原文を使う。Superwhisper 自身の自動貼り付けには反映されない。

通常のウェイク入力で原文を保護すると、下線付きのチェックが出る。整文の結果が空文字列で確定した場合も同じ。チェックをクリックするか Ctrl+Shift+F9 で履歴を開く。Mac は「原文をコピー」を押す。Windows は「【原文】」の行を選んで Enter を押す。貼り付け先を確認し、誤った文があれば選択してから貼り付ける。二重入力を避けるため、VoiceSwitch は自動で貼り直さない。

前の入力を処理している間に次の通常の音声入力を終えると、後の入力は保存も送信もされない。Mac のメニューバーか Windows のトレイ通知に未送信の案内が出たら、処理が終わってからもう一度話す。続いて出る完了マークは前の入力のもの。メニューバーを隠している場合や通知を制限している場合は、案内が見えないことがある。

翻訳や匿名化には別の表示名を使い、保護対象に含めない。保護を有効にすると、別モードかモード不明の録音からは変換済みの `llmResult` だけを取り込む。変換をしない別モードの原文も履歴と送信には使わない。変換待ちで時間切れになった場合や、待機中に二つ以上の新規録音フォルダが見つかった場合は送信しない。

例えば、`dictation` に `"transcriptReplacements": {"アオペン": "AoPen"}` を追加すると、「アオペンを開く」を「AoPenを開く。」に整えた結果をそのまま使う。「開かないで」が「開いて」に変わったり、数字や小数点が変わったりすれば原文を使う。この照合では原文を書き換えない。空の項目は無視する。意味が文脈で変わる語は登録しない。

トップレベルの `maxSeconds`（見本は 2.5）は、短いウェイクワード発話の上限。入力の上限ではない。

`earlyWakeMs` を設定すると、発話中も指定した間隔で起動語を調べます。録音に残す発話前の無音は間隔に含めません。アクションを登録した場合は、この設定を省略しても短い間に起動語を調べます。

「音声」と「音声入力」を両方登録すると、短い語の確定には150ミリ秒の間を置きます。「音声入力の設定」のように起動語自体を話題にする文も、起動語に続けて本文を入力する場合は読点か間で区切ります。先頭が共通の語や文の続きを区別するため、反応が100ミリ秒を超える場合があります。

`windows.actions`（任意。Windows の入力モード。Mac の `macOS.actions` に当たる）を設定すると、ウェイクワードごとに専用の URL を開ける。URLを開く項目は `name`・`wakeWords`・`url` と、任意の `superwhisperMode`（無ければ `dictation.superwhisperMode`）、任意の `shortcut`（`pauseShortcut` と同じ書き方。例 `"Control+Shift+F6"`。ウェイクワードなしでそのアクションを始める）。既定のウェイクワードが一致しなかったときだけ、設定順に試す。録音は通常の入力と同じで、Superwhisper の結果を URL の `input=` に入れて `rundll32 url.dll,FileProtocolHandler` で開く。ペインへの送信と貼り付けはしない。URL は `macOS.wakeURL` と同じ規則で読み込み時に検査する。早期ウェイクの判定は既定のウェイクワードと各アクションを設定順に使い、既定のウェイクを優先する。例は [config.example.windows-url.json](config.example.windows-url.json)。Windows 実機での確認は未実施。

Grok Bot への送信（任意）: ウェイクワードで Grok Bot のプロンプト入力欄に文章を送れる。Windows は `windows`、Mac は `macOS` の下に、`inputParam: "text"` を付けた項目を足す（Grok Bot のプロンプトリンクは `input=` ではなく `text=` を読む）。

```json
"windows": {
  "actions": [
    {
      "name": "grokbot",
      "wakeWords": ["グロック", "grok bot"],
      "url": "grokbot://app/v1/prompt?id=YOUR_BOT_ID",
      "inputParam": "text"
    }
  ]
}
```

`YOUR_BOT_ID` は、Bot のメニューの「Copy link」で得たリンクの末尾の ID に置き換える。実際の ID はリポジトリに入れない。「グロック」と言ってから本文を話すと、その Bot の入力欄に本文が入った状態で開く。自動では送信しないので、送信ボタンは自分で押す。入力欄にすでに文字があるときは書き込まない。全体の例は [config.example.grokbot.json](config.example.grokbot.json)、文字数などの制限は [docs/grokbot-message.md](docs/grokbot-message.md)。Windows の PC 1 台（2026-10-29）では、`id` の有無にかかわらず、プロンプトリンクを開いても入力欄は空のままだった。原因は分かっていない。

### Webhook への送信（Windows・Mac）

アクションは URL を開く代わりに、音声入力の内容を Webhook へ POST することもできる。受け手は何でもよく、`https://` で、Bearer トークンと `multipart/form-data` を受け付ければ足りる。Grok Bot に送信ボタンを押さずに指示する使い方はその一例で、Cloudflare Worker を経由して送る（下の例）。アクションに次のキーを書くと POST になる。

- `url`: 送り先。`https://` で始める。
- `tokenEnv`: トークンを入れた環境変数の名前。`Authorization: Bearer <トークン>` として送る。トークンは config に書かない。Windows は `setx <変数名> <トークン>` を実行してから、トレイを起動し直す。Mac はアプリの環境に変数が必要で、たとえば `launchctl setenv <変数名> <トークン>` の後にアプリを起動し直す。
- `fields`（任意）: multipart のフィールド名と値の組。値の中の `{text}` は音声入力の内容に、`{recordedAtMs}` は現在の Unix 時刻（ミリ秒）に置き換わる。それ以外の文字はそのまま送る。`fields` を書かなければ、Pebble Index の Webhook（文字起こしのみ）と同じ `{"transcription": "{text}", "recordedAt": "{recordedAtMs}", "client": "ring"}` を送る。POST のアクションには `inputParam` を書けない。フィールド名を変えたいときは `fields` で書く。

Grok Bot 向けの例（既定のフィールドをそのまま書いたもの）:

```json
{
  "name": "grokbot-webhook",
  "wakeWords": ["ボットに送信"],
  "url": "https://YOUR-WORKER.workers.dev/",
  "tokenEnv": "VOICE_SWITCH_GROKBOT_TOKEN",
  "fields": {
    "transcription": "{text}",
    "recordedAt": "{recordedAtMs}",
    "client": "ring"
  }
}
```

ほかの受け手の例として、`message` と固定の送信元を求めるなら `"fields": {"message": "voice: {text}", "source": "pc"}` と書く。送るのは `fields` の中身だけで、JSON の本文も、ほかのヘッダーも、音声も付けない。2xx を成功とし、それ以外は失敗として応答の先頭をログに出す。再送はせず、30 秒でタイムアウトする。ログには `dictation delivered: post <name>` か `dictation action <name> failed: <理由>` が出る。本文はログに出さない。

### シェルコマンドへの受け渡し（Mac）

アクションは URL の代わりに、音声入力の内容をシェルコマンドへ渡すこともできる。`url` の代わりに `command` を書く。アクションにはどちらか一方だけを書く。`tokenEnv`・`fields`・`inputParam` は `url` が必要で、`command` と並べると設定エラーになる。コマンドは `/bin/sh -c` で動くので、`~` や `$VAR` はシェルと同じく展開される。音声入力の内容は末尾の改行なしで標準入力に届き、書き終えると標準入力は閉じる。コマンドの標準出力は捨て、標準エラーはログに出る。終了コードが 0 以外なら `command exited <status>: <command>` と記録し、渡せたときは `dictation delivered: command <name>` と記録する。Windows はこのキーを無視する。

もともとの用途は [keypipe](https://github.com/nekowasabi/keypipe) の規則を音声からも使うことで、ひとつの規則がキーボードとマイクの両方に効く。keypipe の規則に `name` を付け、アクションからはその名前を `--rule` で呼ぶ。シェルは keypipe 側に一度だけ書く。

```json
{
  "name": "annotate",
  "wakeWords": ["注釈"],
  "command": "/usr/local/bin/keypipe --rule annotate ${VOICE_SWITCH_APP:+--app \"$VOICE_SWITCH_APP\"}",
  "superwhisperMode": "voice_switch"
}
```

- バイナリは絶対パスで書く。アプリの launchd の `PATH` では `keypipe` が見つからない。keypipe の設定が既定の場所（`~/.config/keypipe/config.json`）にあれば `--config` は省ける。
- `superwhisperMode` には `autoPaste` が `false` のモードを指定します。自動貼り付けを無効にできない場合はコマンドを実行しません。
- `VOICE_SWITCH_APP` には音声入力の宛先だったアプリの bundle id が入る。不明なら空。これを `--app` で渡すと、keypipe の `when.app` は voice-switch ではなく、入力していたアプリに一致する。keypipe は `--app ""` を `""` というアプリ名として読み、最前面のアプリには戻らない。そのため `${VOICE_SWITCH_APP:+...}` の形で、値が空のときはフラグごと省く。keypipe はそのとき最前面のアプリを使い、それはフォーカスを戻した宛先になる。
- `--rule` は、`trigger` と `hotkey` のどちらの規則でも、その `name` の規則を動かす。音声入力の内容は、`focus` にかかわらず規則のシェルの標準入力・`$1`・`KEYPIPE_INPUT` に届く。その名前の規則が無いときや、規則の `when`・`deny` で止まったときは keypipe が 2 で終了し、ログには `command exited 2: <command>` と出る。
- keypipe の `replaceInput` 出力は音声からは何も起こさない。書き換えた行は標準出力に出るが、捨てられる。代わりに `output.shell`・`notify`・`background` を使う。

アクションで待機に入ったことは、音と HUD で分かる（どのアクションでも共通。Webhook に限らない）。効果音がオンなら、音声入力の 1 音ではなく上がる 2 音が鳴る。アクションに `icon` を書くと、HUD のマイクの代わりにそのアイコンを出す。Windows は `.exe` を指せばアプリのアイコンを読む（例: `"%LOCALAPPDATA%\\Programs\\Grok Bot\\Grok Bot.exe"`）。Mac は `.app` を指せばアプリのアイコンを読む（例: `"/Applications/Grok Bot.app"`）。それ以外のパスは画像ファイルとして読む。読めないときはマイクのまま。

メニューは、一時停止（マイクを放す）、マイク、設定ファイルを開く、ログを開く、ログイン時に起動、終了。

macOS でマイクの接続に合わせて待ち受けを止めるには、`config.json` の最上位に `"pauseWhenMicrophoneConnected": "Wireless Mic Rx"` を追加してアプリを再起動します。マイク名はメニューバーの **マイク** に表示される名前をそのまま指定します。接続中は待ち受けを止め、切断すると再開します。手動で一時停止した場合は、切断後も停止したままです。この項目を省略するか `null` にすると無効です。

### macOS で VoiceSwitch が本文を貼り付ける

VoiceSwitch は録音をファイルで Superwhisper に渡し、返ってきた本文を一度だけ貼り付ける。Superwhisper 自身にも貼り付けさせると二重になるため、専用モードを使う。

1. Superwhisper で、表示名が重複しない専用モードを作り、自動貼り付けを明示的にオフにする。英訳やスクリプトは使わない。
2. `dictation.superwhisperMode` と `dictation.pasteMode` に、そのモードのキーを書く。
3. 専用モードで言語モデルを使う場合は、表示名を `dictation.preserveTranscriptModeNames` に加える。加えないと、VoiceSwitch は録音を渡さない。言語モデルを使わなければ、書き直しを待たずに本文が返る。

呼びかけなしで話し始めるには `dictation.noWakeWord.autoIdle` を有効にする。終了キーと停止語で終えると貼り付け、無音で終えると履歴だけに残す。
`dictation.transcriptReplacements` に登録した語は、VoiceSwitch が貼り付ける直前に置き換える（macOS のみ。Superwhisper の自動貼り付けには効かない）。例えば `{"スラック": "Slack"}` で「スラックを開く」は「Slackを開く」になる。長い語を優先し、置き換えた結果は再び置き換えない。語の区切りは見ないので、「ハイク」を登録したら `"ハイクオリティ": "ハイクオリティ"` のように、変えたくない長い語も登録する。一つの語に聞き取りの揺れがいくつもあるときは、全体を配列にして `[{"before": ["スーパーウィスパー", "スーパービスパー"], "after": "superwhisper"}, {"before": "スラック", "after": "Slack"}]` と書く（`before` は文字列でも配列でもよい。二つの書き方は混ぜられない。Windows も両方を読む）。履歴とジャーナル、ウェイクアクション、ペインへの振り分け、依頼の振り分けには、置き換える前の本文を使う。

`dictation` に `"trimBracketPunctuation": true` を書くと、語を置き換えたあとの貼り付ける文章から、括弧の前後に認識が入れた句読点を消す（macOS のみ。書かなければ無効）。`(、例。)。` は `(例)` になる。消すのは、開き括弧の直後の「、」「。」、閉じ括弧の直前の「、」「。」、閉じ括弧の直後の「。」。`「A」、「B」` のような、閉じ括弧の直後の「、」は残す。認識が自分で書いた括弧にも効く。

`dictation` に `"trimSymbolPunctuation": true` を書くと、辞書で置き換えた括弧以外の記号の前後から「、」「。」を消す（macOS のみ。書かなければ無効）。「ダッシュ」を `——` で登録すると、「そう。ダッシュ、次」は `そう——次` になる。間と本当の句読点は区別できないので、`%` のようにあとに句読点が続きやすい記号を登録するときは無効にする。

`dictation` に `"spokenSymbols": true` を書くと、記号に置き換える語を読みで探す（macOS のみ。書かなければ無効）。「まるかっこ」を登録すれば「丸括弧」「丸カッコ」にも当たる。開いている括弧の名前をもう一度言うと閉じるので、「鍵かっこ、例、鍵かっこ」は `「例」` になる（句読点は `trimBracketPunctuation` が消す）。名前のあとに「閉じ」と言っても閉じ、その登録は要らない。読みが 3 文字以下の名前は同音語があるので、登録した表記だけに当たる。「二重鍵かっこ」のように漢字が別の読みになる表記は、`before` に足す。

変換中や保護された欄など、貼り付けの安全を確認できない場合は貼らず、履歴に残す。Superwhisper が結果を返さなかったときは、貼らず履歴にも残らない。
`make logs` の `superwhisper handoff:` と `file handoff: delivery=` を同じ `sid` で照合できる。[実機の検証手順](verify/realtime/README.md)も参照。

WezTerm では、ウィンドウを一つにしてローカルの tmux に接続する。録音開始時と貼り付け直前で同じペインを確認できたときだけ、Enter を送らず本文を貼り付ける。

## ペインへの振り分け（tmux と Jev）

入力の本文は、`tmux list-panes -a -F '#{pane_id}\t#{window_name}\t#{pane_title}\t#{pane_current_command}'` から作る閉じたカタログと照合する。macOS では `/usr/bin/env` 経由で実行する。Windows では `wsl.exe -e tmux ...` として実行するので、対象は WSL の中の tmux。アプリは tmux サーバを起動しない。tmux が失敗したか、サーバが無いときは、何も送らず失敗をログする。本文に、空でないラベルが大文字小文字を無視した部分文字列として含まれると、そのペインはヒットする。ラベルは、ペインのタイトル、ウィンドウ名、現在のコマンド。Linux では、`/proc` からそのペインに見つけた許可リストのエージェント名（`claude`、`aider`、`gemini`、`copilot`、`codex`、`devin`、`hermes`、`opencode`、`pi`、`grok`、`cursor-agent`）もラベルになる。Mac と Windows には `/proc` の走査が無いので、タイトル、ウィンドウ名、コマンドだけが一致する。

アプリの環境に `TYPESAFE_API_KEY`（無ければ `JEV_API_KEY`）があると、入力の本文とペインのラベル（id、ウィンドウ名、タイトル、コマンド、エージェント名）を TypeSafe の `https://api.typesafe.ai/v1/systemone`（モデル `jev-latest`）へ、「話者が名指ししているのは列挙したどのペインか、あるいは無いか」という 1 つの選択質問として送る。Finder から起こしたアプリと Windows のトレイはシェルの export を見ないので、この変数はアプリが起動する場所で設定する。答えは確信度 0.8 以上のときだけ、カタログに既にあるペインに対してだけ使う:

- ラベルのヒットが 1 つ: それを送る。ただし Jev が確信をもって別のペインか「無い」を答えたときは、何も送らない（`jev rejected`）。
- ヒットが 2 つ以上: Jev が答えたペインがヒットの中にあれば、それを送る（`jev narrowed`）。無ければ何も送らない。
- ヒットが無い: 何も送らない。確信のある答えは提案としてログするだけ。

鍵が無いとき、5 秒のタイムアウト、HTTP エラー、カタログの選択になっていない答えのときは、Jev 無しの規則に戻る。ラベルのヒットがちょうど 1 つなら送り、それ以外は送らない。Jev はカタログに無いペインを足さない。本文は `tmux send-keys -t <pane-id> -l -- <本文>` として argv で渡し、シェルは通さず、`%N` の形の id にだけ送る。入力 1 回につき、`tmux: hits=2 jev=%2@0.87 -> send %2 (jev narrowed)` のようなログを 1 行書く。`jev=off` は鍵が無い、`jev=error` は要求か答えが失敗したことを示す。鍵と入力の本文はログに書かない。振り分けが動いているあいだ、次の handoff は待つ。

0.8 の下限は `scripts/pane_jev_probe.py` から取った。固定のカタログに 8 つの発話を当て、外した 2 つの確信度は 0.49 と 0.52、当たった答えは 0.80 から 1.00 だった。再実行して `tmux:` のログ行を読み、下限を見直す。`scripts/pane_route_proof.py` は Linux の私有 tmux サーバで、Jev 無しの規則を証明する。方針表、ラベル照合、答えの解析は `tests/parity/fixtures/pane_route.json` を通じて Swift と C# で共有している。

手で試していないこと: Swift 側はここではコンパイルしていないので、Mac のビルドと Mac での実入力は確認済みとは書かない。Windows では、`wsl.exe` が tmux に届くこと、日本語が `wsl.exe` の往復で壊れないこと、実入力が WSL のペインに届くことは実行していない。WSL 上の `make win-test` が C# のロジックを、proof スクリプトが Jev 無しの規則をそれぞれ検証する。

## スティッキー貼り付け（macOS のみ、オプトイン）

`macOS.stickyTarget` を `true` にすると、`macOS.stickyWakeWords` のウェイクワードで始めた録音だけが対象になる。通常のウェイクワードは従来どおり前面のアプリに貼る。発話の開始時に前面の入力欄または tmux ペインを覚え、ユーザーが別のアプリへ移っても、そこへ貼り付ける。Return を押すのは `macOS.stickyEnterApps`（bundle ID の一覧。tmux ペインは端末の bundle ID、例 `com.googlecode.iterm2`）に書いたアプリだけ。対象が前面に来るまで待ち、来なければ貼らずにクリップボードに残す。貼り付け後に、貼り付け開始時に前面だったアプリへ戻る。メニューの「スティッキー貼り付け」でも切り替えでき、設定より優先される。既定はオフ。セキュアな入力欄には貼り付けず、対象が 3 分で失効したときや貼り付けできなかったときはテキストをクリップボードに残す。

Ghostty、WezTerm、Terminal、iTerm2でのスティッキー貼り付けは、対象ウィンドウが一つでローカルのtmuxペインが一意のときに行います。通常のシェルやリモートのtmuxなど、ペインを確認できない場合は貼り付けとReturnを見送り、本文をクリップボードに残します。

## 小声で入力する（Whisper Mode）

口元のマイクで話した声を拾いにくいときは、`config.json` の最上位で `"whisperMode": true` を指定します。Mac と Windows の音声入力に使えます。Windows のコマンドモードでは使えません。

周囲が静かなときに発話を検出する下限を下げ、途中の弱い子音も同じ発話に含めます。録音の音量は変わりません。近くの物音を拾いすぎる場合は `false` に戻すか、この設定を削除してください。手元の音声で違いを調べるには、設定の変更前後に `voice-switch --check a.wav` を実行します。

Superwhisper に渡す録音の前後を切るときも、周囲の音量を基準にします。途中で声が大きくなっても、その前後の小声を残します。自動録音では小声も `minHandoffMs` の判定に含めます。発話の前後に残す余白は含めません。

騒音下で「入力ストップ」が二つの発話に分かれる場合は、最上位の `hangoverMs` を `300` から `420` にすると改善することがあります。間を長く取る分、発話の終了判定は 120 ミリ秒遅くなります。

## CLI

- `voice-switch --check a.wav` は、ファイルを VAD と音声認識に通して、発話ごとの判定を出す。
- `voice-switch --simulate a.wav` は、マイクの代わりに1つのファイルを本番の経路へ流す。

## main には無い

[PR #3](https://github.com/nekowasabi/voice-switch/pull/3) は開いたままで、未マージ。この節は現在の `main` の動作ではない。

そのブランチでは、空でない `llmResult`（無ければ `result`）を、シェルを通さず argv で渡す。

```
/usr/bin/env computer-use-jev -goal <本文>
```

空白だけなら起動しない。終了は待たない。終了コードが非ゼロならログだけ残す。`-key` は渡さない。`TYPESAFE_API_KEY` はソースにも設定にも書かない。CLI が鍵を読むなら、その環境変数を読む。このリポジトリに鍵の値は無い。

そのブランチの Mac ビルド成功は書いていない。フォーカスを変えたあとも superwhisper がペーストするかは、確認済みとは書いていない。

## macOS の URL スキーム実行設定

メニューの「設定ファイルを開く」から、既存の JSON オブジェクトに次を追加します。

```json
"macOS": {
  "wakeURL": "superwhisper://record/start",
  "stopURL": "superwhisper://record/stop"
}
```

`wakeURL` は `command`、`stopURL` は `stopCommand` より優先され、シェルを介さず
`/usr/bin/open` に URL を一引数で渡します。互換性のため `command` は引き続き必須です。
各 URL の省略・null は従来コマンドに戻り、空文字列や不正 URL は設定エラーになります。
Windows .NET は `macOS` を無視し、従来のコマンドを使います。

ウェイクワードで URL を実行するには **`dictation` オブジェクトを削除してコマンドモードにします**。
既存のディクテーション中の停止処理や Superwhisper への WAV 引き渡しは変更しません。
`stopURL` は `skipWhileMicInUseBy` のアプリがマイクを使用中の場合だけ実行されます。
URL の空白は `%20` にし、シェル用の引用符を付けないでください。
不正な再読込はログに記録し、前の有効な設定を維持します。

[完全な設定例](config.example.macos-url.json)と[詳細・Mac 確認手順](docs/macos-url-actions.md)を参照してください。
Mac で `make build`、`make url-test` を実行後、別の設定コピーで次を実行すると、
voice-switch のマイクを使わず URL を確認できます（Superwhisper の録音を開始します）。

```sh
VOICE_SWITCH_CONFIG="$PWD/config.example.macos-url.json" .build/release/voice-switch --fire
```

URL 起動失敗時は非ゼロ終了となり、ターミナルまたは「ログを開く」で詳細を確認できます。
クラウドでは静的検証のみ実行済みです。Swift / .NET SDK がなく、Mac ビルド、
LaunchServices、実マイク、Superwhisper の録音・文字起こし・貼付の一連の動作は未確認です。

上の例は[公式の deep link 仕様](https://superwhisper.com/docs/modes/switching-modes)にある
開始専用・停止専用 URL を使います。`superwhisper://record` はトグルなので、
繰り返すと状態を反転させます。`--fire` の再実行で開始状態が維持されることを確認し、
停止は Superwhisper の UI、またはテスト用コピーの `wakeURL` を `/record/stop` に変更して確認してください。


## 口述した依頼を送る（macOS）

`dictation.triage.enabled` を `true` にしてアプリを再起動すると、配送先が `history` または未設定の新しい発話を裏で振り分けます。メニューバーの「依頼」を開くと「確認が要るもの」「まもなく送る」「送った」が並びます。アイコンに出る数字は要確認の件数です。「まもなく送る」から取消や即時送信ができ、画面上部で自動送信を一時停止できます。送信中にアプリが終了した依頼は「送ったか不明」になります。再起動後に送信済みとするか、やり直すかを選べます。「送った」で種類を直すとラベルが残ります。

`dictation.triage` の設定例です。

```json
{
  "enabled": true,
  "graceSeconds": 300,
  "routes": {
    "self_task": {"command": "/絶対パス/voice-switch/scripts/memo-inbox-add task", "heavy": false, "graceSeconds": 60},
    "write_text": {"command": "/絶対パス/voice-switch/scripts/memo-inbox-add draft", "heavy": false},
    "look_up": {"url": "grokbot://prompt?text={text}"}
  }
}
```

種類は `self_task`（自分の作業）、`write_text`（下書き）、`look_up`（調べもの）、`computer_change`（PC への変更）、`delegate`（作業依頼）です。送り先にはURL、HTTPS POST、標準入力で本文を受け取るコマンドを指定できます。指定欄に書く `target` は開始語かショートカットで呼び出します。メモ用スクリプトには Python 3 が必要です。`VOICE_SWITCH_MEMO_INBOX` または `~/repos/changelog/voice-switch-inbox.jsonl` に JSON を 1 行追記します。changelogmemo は直接書き換えません。changelogmemo を書くのは changelog スキルだけで、次に動いたときに取り込み待ちの行を取り込みます。2 つが同じファイルを書くことはありません。

候補を配列で並べ、`delegate` か `look_up` に `"name": "Muse（依頼）"` または `"callNames": ["Muse", "ミューズ"]` を登録すると、名前を指定しない依頼は候補の順にかかわらずMuseを優先します。「検索君、天気を調べて」のように別の登録先を指名した場合は指名が優先されます。Museがない場合は従来の候補順を使います。

メモに残す意思が明確なときだけメモ用の処理に渡します。依頼の種類が曖昧な場合はMuseを候補として確認を待ちます。送信を撤回した場合や宛先が重複する場合も自動送信を見送ります。再起動時に以前の既定宛先が現在の既定と異なるときは確認を求め、利用者が自分で変更した宛先は引き継ぎます。

猶予の既定は 300 秒で、送り先ごとに上書きできます。`heavy` の既定は `true` です。答えが迷いの帯にある、種類が複数ある、送り先がない、重い送り先の追加確認が 0.7 未満、重い送り先の最初の 5 件、60 秒以内に同じ送り先への依頼がある場合は、利用者の確認が必要です。Jev のキーがない場合も確認が必要です。振り分けは既定では無効です。

しきい値はジャーナルのルートにある `.triage/thresholds.json` から読み、画面で付けたラベルは `.triage/labels/<端末>-app.jsonl` に記録します。依頼の状態と猶予の締め切りは `~/Library/Application Support/voice-switch/proposals.jsonl` に記録します。

[依頼の送信設計](docs/journal-triage-execution.md)

## ウェイクワードなしの録音（実験的）

`dictation.noWakeWord` の `followup`、`autoIdle`、`relaxedReadingDistance2` は個別に指定できます。すべて既定では無効です。Mac では `dictation.superwhisperMode` も必須です。

自動で始まった録音の文字起こしは、その場では履歴に入ります。`dictation.superwhisperMode` が `autoPaste: false` のモードなら、そのモードに切り替えて Superwhisper で変換します。そうでなければ端末内で文字起こしします。macOS で依頼の振り分けを有効にすると、自動録音も裏で分類します。分類時に Jev へ送るのは、本文、録音の始まり方、アプリ名、作業名、端末の時刻、同じ端末から直前 60 秒以内の一覧対象の発話最大 2 件（本文と経過秒数）です。重い送り先の追加確認には、種類と送り先の名前も使います。自動録音中も Escape は前面アプリで使えます。停止語または録音の終了キーで自動録音を終えると、手前のアプリに通常の音声入力として貼り付ける扱いになります。起動語や開始キーによる新しい録音には、それ以前の自動録音を含めません。履歴は最大50件、30分間保持し、アプリ終了で消えます。ジャーナルは別途ディスクに残ります。

- Ctrl+Shift+F10 は手動録音の開始
- Ctrl+Shift+F9 または HUD のクリックは履歴
- Windows の Ctrl+Shift+F8 は直近の取りこぼしに MISS ラベルを付ける
- config.json の `pauseShortcut`（例 `"Control+Shift+F7"`）は一時停止と再開を切り替える。書かなければ登録しない。修飾キーは `Control`・`Shift`・`Alt`（Mac は Option）・`Meta`（Mac は Command、Windows は Win）、キーは `KeyA`〜`KeyZ`・`Digit0`〜`Digit9`・`F1`〜`F12`（Windows は `F24` まで）・`Space`・`Escape`・`Enter`・`Tab`・`Backspace`。読むのは起動時だけなので、変えたらアプリを再起動する
- macOS: `"pauseDuringMeet": true` にすると、Chrome か Edge がマイクを使う間（Google Meet の通話中）は待ち受けを止め、手放したら再開する。手動で一時停止していた場合は再開しない。Meet 以外でもこれらのブラウザがマイクを使えば止まる。書かないか `false` なら無効。読むのは起動時だけ

ウェイクワードと Ctrl+Shift+F10 の録音は貼り付けを Superwhisper に任せ、結果を履歴にも残します。自動録音を保存したときと、通常のウェイク入力で整文の変更から原文を保護したときに、HUD に下線付きのチェックが出ます。

### 雑音と咳払いを Superwhisper に渡さない

自動録音は、Superwhisper を開く前に次の 3 つの確認を通ります。ウェイクワードと Ctrl+Shift+F10 の録音には適用しません。

1. 有声区間（前後の無音・微弱雑音を除いた区間）が `noWakeWord.minHandoffMs`（既定 500 ms）以上あること。macOS では、停止語で終えた録音は 500 ms を超える設定でも 500 ms で判定します。短ければ `dictation dropped: automatic audio shorter than minHandoffMs` と記録して捨てます。
2. Silero VAD が32ミリ秒の区間で声を検出すること。Macでは2区間以上、Windowsでは1区間以上が必要です。条件に届かなければ `dictation dropped: automatic audio had no speech` を記録します。
3. 2 つの認識器の書き起こしから単独のフィラー・息・咳・相づちだけの発話を除いたうえで、順序どおり共通する文字が 3 文字以上あること。Mac は Apple Speech と `speech.cpp` の `parakeet-tdt_ctc-0.6b-ja-dialogue`（未導入時は Whisper large-v3-turbo へフォールバック）、Windows は [speech.cpp](https://github.com/nyosegawa/speech.cpp) の `parakeet-tdt_ctc-0.6b-ja-dialogue` と Qwen3-ASR 0.6B を使います（BUILD.md を参照）。咳払いからは認識器ごとに別の言葉が出ますが、話した言葉はどちらでも同じになります。咳払いやフィラーは `dictation agreement: shared=<n>` に続けて `dictation dropped: automatic audio had no agreed words` と記録して捨てます。録音中に一致した録音は、渡す前の確認を省きます。

「うん」「はい」のような短い相づちは、3 つ目の確認で捨てられることがあります。macOS では、再生音を検出した自動録音に限り、音声や単語の検査が利用できないまま終わると引き渡しを見送ります。途中で再生が止まった場合も同じです。再生を検出しなかった場合や Windows では、利用できない検査を記録して省略します。`voice-switch --check a.wav` は、標準エラーに `voiced=` と `agreed=`、2 つの書き起こしを出します。ファイルが残る理由と捨てられる理由を確かめるときに使えます。

Mac 未検証。実機での音声・権限・UI と精度の評価はまだ必要です。[実装と設定](docs/no-wake-word/implementation.md)、[実機チェック](docs/no-wake-word/native-validation.md)、[合格ライン](docs/wake-acceptance.md) を確認してから有効にしてください。
