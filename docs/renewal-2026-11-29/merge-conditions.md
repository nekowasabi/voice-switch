# マージの条件（2026-11-29）

PR を人の確認なしでマージしてよいかを、`python3 tests/merge_gate.py origin/main` が 1 行で答える。`auto: …` なら終了コード 0、`human: …` なら 1 で、`human` には当てはまった理由をすべて並べる。パスや例外の文に改行や制御文字があっても、エスケープして 1 行に保つ。

## 人の確認が要る PR

次のどれかに当てはまる PR は、人がマージする。判定器が確かに読めないものは、すべて人に回す。

1. 判定器とその入力（`tests/merge_gate.py`、`tests/diff_rules.sh`、`tests/boundary_entries.py`）に触れる。新しく足す場合も含む。`check_re` を書き換えても逃げられないよう、パスで決める。
2. 既にある検査ファイルを変える、または消す（名前の変更も含む）。検査ファイルの範囲は判定器の側にある `tests/diff_rules.sh` の `check_re` と同じで、`tests/`、`dotnet/VoiceSwitch.Windows.Tests/`、`.claude/skills/verify-*`、`.github/`、`Makefile` を指す。新しい検査ファイルを足すだけなら当てはまらない。
3. lint の基準（`tests/lint/*-baseline.txt`）に行が増える、基準を消す、または種類を変える（シンボリックリンクにするなど）。テキストのまま行を消すだけなら当てはまらない。
4. git がバイナリと見なす変更がある（`--numstat` が `-` を返す）。`.gitattributes` で差分を隠したテキストもこれに入る。
5. 依存、ビルド、CI に触れる。`Package.swift`、`Package.resolved`、`Vendor/`、`*.csproj`、`*.props`、`*.targets`（`Directory.Build.props` と `Directory.Build.targets` を含む）、`global.json`、`nuget.config`、`.gitmodules`、`.github/` が対象になる。
6. lint、型検査、git、フックの設定に触れる。どのディレクトリでも `.gitattributes`、`ruff.toml`、`pyproject.toml`、`setup.cfg`、`pyrightconfig.json`、`mypy.ini`、`.swiftlint.yml`、`.swiftformat`、`.swift-format`、`.editorconfig`、`.shellcheckrc` が対象で、ほかに `.githooks/` と `tests/lint/`（基準の行を消すだけの変更は除く）が入る。
7. 組み込むモデルや資源に触れる。`Resources/` の下（`Package.swift` の `.copy("Resources/…")` と csproj が組み込む `silero_vad.onnx` を含む）と `*.onnx` が対象になる。
8. 規則の文書に触れる。`docs/renewal-*/`、`CLAUDE.md`、`AGENTS.md` が対象になる。
9. base の `tests/no-verification.txt` に載ったファイルに触れる。注記が「no verification yet」か「tested by …」かは区別しない。
10. 追跡中のファイルが HEAD と違う（コミットしていない変更がある）。`diff_rules.sh` は作業ツリーも読むため、二つが別の木を判定しないようにする。
11. `tests/diff_rules.sh` が落ちる、または `PASS` の行を出さない。本番コードと既存の検査ファイルを同じコミットで変えた場合、抑制や終了コードを捨てる書き方を足した場合（一覧は `diff_rules.sh` の `pat`）、git のコマンドが失敗した場合がこれに当たる。
12. 判定できない。base が見つからない、git が失敗する、git の出力を読めない場合などで、迷ったら人に回す。

判定器と `diff_rules.sh` は、呼び出し元の `GIT_*` 環境変数を捨て、`GIT_CONFIG_NOSYSTEM=1` と `GIT_CONFIG_GLOBAL=/dev/null` で git を動かす。差分は `--no-color --no-ext-diff --no-textconv` で取り、`diff_rules.sh` の行の差分には `--text` も付ける。`--numstat` にだけは `--text` を付けず、バイナリを `-` のまま受け取って人に回す。

## どの PR にも要ること

必須の検査 `check` と `windows` が、main に追いついたブランチで通ること。これは main の保護が強制する。`merge_gate.py` はこれを見ない。

## CI での表示

macOS の CI は PR ごとに判定を表示する。必須の検査ではなく、`human` でも検査は落ちない。表示の段は、必須のビルドと検査と lint の後に、2 分の時間制限付きで走る。

CI は PR の判定器を使わない。base ブランチの `tests/merge_gate.py` と `tests/diff_rules.sh` を `git show` で一時ディレクトリに取り出し、PR のチェックアウトをデータとして判定する。base にまだ判定器が無いときは `human` を出す。

ただし、表示の段そのものは PR の `.github/workflows/macos.yml` が決める。PR がこのファイルを書き換えれば表示も変えられるため、CI の表示は自動マージの根拠にならない。自動マージに使うなら、main の判定器を信頼できる場所で走らせる。

## 自動マージ

GitHub の自動マージは今は切ってある。`auto` の PR に自動マージを使うかは、利用者が決める。
