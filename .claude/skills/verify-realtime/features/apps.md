# アプリの種類: 貼り付け先の欄

## Sub-features

貼ってよいか、どの本文を貼るか、いつ待つかは `Sources/voice-switch/PasteField.swift` が決め、`sh tests/macos/PasteField/run.sh` が 30 行で検査する。2026-12-20 に規則を次のように変えた。

| 項目 | 欄が見せるもの | 例（2026-12-20 に測った） | 合格条件 | 状態 |
|---|---|---|---|---|
| K1 | 値を書き込めると言う欄 | TextEdit、Muse | 改行を残して貼る | TextEdit は合格（R2）。Muse は判定のみ合格、実機は未検証 |
| K2 | 書き込めると言わない場所（グループ、ウェブ領域、ウィンドウ、読み取り専用の文字領域、何も見せない） | Helium、Firefox、Notion、Herdr、Ghostty、Rex | 改行を空白にして 1 行で貼る（端末で改行がコマンドを実行するため） | 判定のみ合格。実機は `verify.py opaque`（未検証） |
| K3 | 打てないと分かる役割（ボタン、一覧、表、メニュー項目など 10 種） | Finder の一覧 | 貼らない。履歴と失敗表示 | 判定のみ合格 |
| K4 | WezTerm のウィンドウ | WezTerm + tmux | 同じ tmux ペインに 1 行で貼る | 変更前は合格（R5）。変更後は未検証 |
| K5 | パスワードの欄、または安全な入力が有効 | AXSecureTextField | 貼らない。履歴と失敗表示 | 判定のみ合格 |
| K6 | 日本語入力を選んでいて、変換中の文字が無い | ATOK | 貼る | 判定のみ合格。実機は `VS_TEST_IME=… verify.py opaque`（未検証） |
| K7 | 変換中の文字がある | ATOK で未確定の文字 | 貼らない。履歴と失敗表示 | 判定のみ合格。変換中の範囲を見せないアプリ（ブラウザー、Electron）では見分けられず貼る（受け入れた制限） |

貼り付けの前後の決まり（同じ検査が見る）:

- 結果が届く前の 1 秒にキーやマウスの入力があれば、静かになるまで最大 5 秒待ってから貼る。以前は断って履歴にだけ残した（04:15:53 の実例）。
- 断るときは必ず `paste: refused <理由>` をログに残す。貼る直前には `paste: field role=… writable=… secureInput=…` を残す。
- Superwhisper が直接録音していて、Cmd+J か停止語で終えたのに結果が無いときは、voice-switch が自分で聞き取った本文を貼る。起動語で始めた録音は、無音で終えたときも貼る。自動で始めた録音を無音で終えたときは履歴だけに残す。結果を待つ間に利用者が別のアプリへ移っていたときも、元のアプリを前面に戻さず、履歴だけに残す（ログは `wake merge: the wake-time app is no longer in front`。`tests/macos/PasteField/run.sh` が見る）。録音をファイルで渡す経路で結果が無いときは、貼らず履歴にも残らない（モデル DictationOutput の noresult）。

以前は「文字の欄だと証明できた要素だけ貼る」規則だった。ウェブ、Electron、独自描画のアプリは打てる欄でも証明できる情報を見せないので、今は「秘密と、打てないと分かる場所だけ断る」規則にしてある。

貼れないときの決まりは全種類で同じにする: 本文は履歴に一件残り、HUD は失敗表示になり、別のアプリや欄には入らない。

## How to get to it (user POV)

調べたいアプリの入力欄をクリックしてカーソルを置く。その状態で話すと、voice-switch は話し始めたときの前面アプリの欄を調べ、貼ってよい種類のときだけ Cmd+V を送る。

## Driving it with axprobe.swift

```sh
swift .claude/skills/verify-realtime/axprobe.swift                 # 起動中の全アプリ。読むだけで、前面を変えない
swift .claude/skills/verify-realtime/axprobe.swift --front 5       # 5 秒待ってから前面のアプリだけ。待つ間に欄をクリックする
swift .claude/skills/verify-realtime/axprobe.swift com.meta.endo   # バンドル ID で絞る
```

出力はタブ区切りで、列は bundle、role、subrole（読めないときはエラー番号）、writable。欄が見せる事実だけを出し、K1〜K7 のどれに当たるかは上の表と `PasteField` で読む。貼られたかどうかの最終確認は、その欄で実際に話して `~/Library/Logs/voice-switch.log` の `paste: refused` と `delivery: done|failed` を見る。

## Gotchas

- 裏にいるアプリは、前面の要素を返さないか古い要素を返す。種類を決めるときは `--front` を使う。同じ Muse が、欄に入っているときは K1、裏では何も見せない K2 になった。
- Slack や LINE のような送信欄で実際に貼る検証は、人が見ている場で行う。Return は押さない。
- K2 を貼れるようにすると、打てない場所に送る危険も増える。K3 の役割の一覧に無い打てない場所では、Cmd+V が何も起こさず成功表示になる。そういう場所がログの `paste: field` で見つかったら、役割を K3 の一覧と検査の行に足す。
