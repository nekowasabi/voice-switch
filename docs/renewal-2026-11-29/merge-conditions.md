# マージの条件（2026-11-29）

PR を人の確認なしでマージしてよいかを、`python3 tests/merge_gate.py origin/main` が 1 行で答える。`auto: …` なら終了コード 0、`human: …` なら 1 で、`human` には当てはまった理由をすべて並べる。パスや例外の文に改行や制御文字があっても、エスケープして 1 行に保つ。

## 人の確認が要る PR

次のどれかに当てはまる PR は、人がマージする。判定器が確かに読めないものは、すべて人に回す。

1. 判定器とその入力（`tests/merge_gate.py`、`tests/diff_rules.sh`、`tests/boundary_entries.py`）に触れる。新しく足す場合も含む。`check_re` を書き換えても逃げられないよう、パスで決める。
2. 既にある検査ファイルを変える、または消す（名前の変更も含む）。検査ファイルの範囲は判定器の側にある `tests/diff_rules.sh` の `check_re` と同じで、`tests/`、`dotnet/VoiceSwitch.Windows.Tests/`、`.claude/skills/verify-*`、`.github/`、`Makefile` を指す。新しい検査ファイルを足すだけなら当てはまらない。ただし、標準ライブラリと同じ名前の `.py`（`tests/csv.py` や `tests/tomllib/__init__.py` など）を新しく足すと、同じディレクトリから走る既存の検査の import を差し替えるため、人に回す。
3. lint の基準（`tests/lint/*-baseline.txt`）に行が増える、基準を消す、または種類を変える（シンボリックリンクにするなど）。テキストのまま行を消すだけなら当てはまらない。この例外は `tests/lint` の直下にある基準を変更（状態 M）した場合だけで、下のディレクトリの基準や、消した基準には効かない。`diff_rules.sh` と `merge_gate.py` で同じ扱いにしている。
4. git がバイナリと見なす変更がある（`--numstat` が `-` を返す）。`.gitattributes` で差分を隠したテキストもこれに入る。
5. 依存、ビルド、CI に触れる。`Package.swift`、`Package.resolved`、`Vendor/`、`*.csproj`、`*.props`、`*.targets`（`Directory.Build.props` と `Directory.Build.targets` を含む）、`global.json`、`nuget.config`、`.gitmodules`、`.github/` が対象になる。
6. lint、型検査、git、フックの設定に触れる。どのディレクトリでも `.gitattributes`、`ruff.toml`、`pyproject.toml`、`setup.cfg`、`pyrightconfig.json`、`mypy.ini`、`.swiftlint.yml`、`.swiftformat`、`.swift-format`、`.editorconfig`、`.shellcheckrc`（ShellCheck は点の無い `shellcheckrc` も読むので、それも）が対象で、ほかに `.githooks/` と `tests/lint/`（基準の行を消すだけの変更は除く）が入る。
7. 組み込むモデルや資源に触れる。`Resources/` の下（`Package.swift` の `.copy("Resources/…")` と csproj が組み込む `silero_vad.onnx` を含む）と `*.onnx` が対象になる。
8. 規則の文書に触れる。`docs/renewal-*/`、`CLAUDE.md`、`AGENTS.md` が対象になる。
9. base の `tests/no-verification.txt` に載ったファイルに触れる。注記が「no verification yet」か「tested by …」かは区別しない。
10. 追跡中のファイルが HEAD と違う（コミットしていない変更がある）。`diff_rules.sh` は作業ツリーも読むため、二つが別の木を判定しないようにする。
11. `tests/diff_rules.sh` が落ちる、または `PASS` の行を出さない。本番コードと既存の検査ファイルを同じコミットで変えた場合、抑制や終了コードを捨てる書き方を足した場合（一覧は `diff_rules.sh` の `pat`）、git のコマンドが失敗した場合がこれに当たる。抑制の検索は改名を検出して行を比べるため、内容を変えずに移しただけのファイルの行は追加に数えない。検査ファイルの規則のほうは改名を検出せず、改名を削除と追加として数える。
12. 判定できない。base が見つからない、git が失敗する、git の出力を読めない場合などで、迷ったら人に回す。

判定器と `diff_rules.sh` は、呼び出し元の `GIT_*` 環境変数を捨て、`GIT_CONFIG_NOSYSTEM=1` と `GIT_CONFIG_GLOBAL=/dev/null` で git を動かす。差分は `--no-color --no-ext-diff --no-textconv` で取り、`diff_rules.sh` の行の差分には `--text` も付ける。ファイルの一覧は `--no-renames -z` で取り、空白や ASCII 以外の文字を含むパスも名前のまま読む。抑制の検索の差分だけは `-M` で改名を検出する。`--numstat` にだけは `--text` を付けず、バイナリを `-` のまま受け取って人に回す。

## どの PR にも要ること

必須の検査 `check` と `windows` が、main に追いついたブランチで通ること。これは main の保護が強制する。`merge_gate.py` はこれを見ない。

## CI での表示

macOS の CI は PR ごとに判定を表示する。必須の検査ではなく、`human` でも検査は落ちない。表示の段は、必須のビルドと検査と lint の後に、2 分の時間制限付きで走る。

表示の段は、base ブランチの `tests/merge_gate.py` と `tests/diff_rules.sh` を `git show` で一時ディレクトリに取り出し、PR のチェックアウトをデータとして判定する。base にまだ判定器が無いときは `human` を出す。

ただし、同じ job の中では、表示の段より前に PR のコード（`tests/check.sh`、PR が足したテスト、ビルドした本番コード）が動く。PR のコードは、判定が読む ref、環境、`.git/config` を書き換えられる。表示の段そのものも PR の `.github/workflows/macos.yml` が決める。このため、CI の表示は自動マージの根拠にならない。

## 判定の位置づけ

この判定は助言である。不注意な変更（既存の検査を弱める、抑制を足す、設定を変える）を人に回すためのもので、判定を欺こうとする PR を止めるものではない。

人の確認なしのマージには、PR のコードを実行しない信頼できる実行環境が要る。たとえば base の上で動く `pull_request_target` や定期実行のワークフローが、base の判定器を PR のコミットに当て、`auto` の PR だけをマージする形である。これを作るかは利用者が決める。この PR では作らない。

## 限界

次のものは判定器では塞いでいない。1〜4 は欺く意図のある変更でしか起きにくい。5 と 6 は安全側に倒れるか、手元の実行だけに関わる。

1. 同じ job で先に動く PR のコードが、判定の前提（`origin/*` の ref、`$GITHUB_PATH`、`$GITHUB_ENV`、`.git/config`）を書き換える。
2. 大文字と小文字だけが違うパスを足し、大文字と小文字を区別しないファイルシステム（macOS、Windows）で既存の検査を差し替える。パスの規則も大文字と小文字を区別する。
3. 抑制の別の書き方。`pat` は追加された物理行を固定の正規表現で読むので、ツールが受理する書き方をすべては拾えない。対象はよくある書き方に限る。終了コードを捨てる書き方のうち、エラーで止まる設定を切る行と、成功の終了コードで抜ける行は、既存の検証スクリプトと `Makefile` が正しい使い方で使っているため拾わない。
4. シンボリックリンクやサブモジュールなど、通常のファイル以外への変更を種別で区別しない（バイナリと基準の種別の変更だけは人に回す）。
5. 手元で `python3 tests/merge_gate.py` を走らせると、`tests/` のファイルが判定器自身の import（`re` や `ast` など）を差し替えられる。手元で疑わしいときは `python3 -I` で走らせる。CI は判定器を別のディレクトリに取り出して走らせるので、この影響を受けない。
6. C# の抑制属性の名前に触れるだけの文書やコメントも、抑制として落ちる（安全側の誤り）。
7. `tests/merge_gate_cases.py` は CI の必須の段でだけ走り、手元の push 前の検査には入っていない。壊れた判定器に気づくのは CI になる。
8. `tests/boundary_entries.py` は今の判定器が読まないが、判定器の入力として人に回す一覧に残している（人に回る PR が増えるだけ）。
9. `.github/workflows/macos.yml` の表示段のコメントは、PR が判定の規則を書き換えられないと書くが、上の 1 のとおり同じ job の中では言い切れない。この修正の範囲の外なので、まだ直していない。

## 自動マージ

GitHub の自動マージは今は切ってある。`auto` の PR に自動マージを使うかは、利用者が決める。
