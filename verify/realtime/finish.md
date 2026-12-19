# トグルで確定

## Sub-features

R2。終了操作、冒頭補完、貼り付けと履歴。R5 は WezTerm で自動モードの競合と冒頭欠落を確認する。

## How to get to it (user POV)

最後まで話し、Superwhisper の録音トグルを押す。

## Driving it with verify.py

リポジトリ直下で `.claude/skills/verify-realtime/verify.py repeat` を実行する。証跡の各回のログ、画像、本文、journal.jsonl を一覧の基準で照合する。

WezTerm の場合は、接続中の tmux セッション名を指定し、`VS_TEST_SESSION=wezterm .claude/skills/verify-realtime/verify.py wezterm` を実行する。発話中にアプリやペインを変えずに待つ。検証専用ペインの `*.raw` と新規の履歴を照合する。Superwhisper の result にない冒頭が最終入力に一度だけ現れ、末尾まで一致すること。Enter は送らない。

## Gotchas

Superwhisper の複数モードに WezTerm が自動割り当てされている場合、設定値だけで判断せず録音メタデータの modeName を調べる。設定が異なるショートカットを送らない。ファイルを後から開いた場合は失敗。
