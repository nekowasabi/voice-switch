---
name: verify-config-launch
description: 前のコミットで起動できた設定ファイルが、今のコードでも起動できるかを、同じ入力を前のコミットと今のコードに読ませて比べる検査。Config.swift の decoder や検証（ConfigFile.init / load / reloadIfChanged、TriageSettings、NoWakeWordConfig.valid）、config.example*.json、Platform.defaultConfigPath、AppDelegate の起動処理（設定を読めない時のアラート）を変えるとき、必須キーを足すとき、範囲の検査を厳しくするとき、および「設定ファイルを読めません」が出るようになったと言われたときに使う。Windows 側は VoiceSwitchConfig.cs の ConfigLoader.Load / Validate と設定の record（必須の型、範囲の検査）を変えるときに使う。利用者の実際の設定ファイルは見ない。
---

# 設定ファイルの起動互換を確かめる

守る性質は「前のコミットで起動できた設定ファイルは、今のコードでも起動できる」。macOS（Swift の `ConfigFile`）と Windows（C# の `ConfigLoader.Load`）のそれぞれで、前のコミットの読み手と今の読み手を比べる。Windows で破れると、トレイが設定を読めずに起動しない。macOS で破れると、何も変えていない利用者の起動時に「設定ファイルを読めません」のアラートが出て、待ち受けが始まらない（`MacApp.swift` の `ConfigFile(path:)` を呼ぶ起動処理。CLI の `--check` などは `fatal:` を出して終了コード 1 で止まる）。

## いつ触れるか

- `Sources/voice-switch/Config.swift` の `init(from:)`、`decodeIfPresent` と `decode` の切り替え、必須の型、範囲の検査、`ConfigFile.load`。
- `WakeSafety.swift` の `NoWakeWordConfig.valid` のように、設定の値を読み込み時に検査する所。
- `config.example*.json` の追加・編集・削除。
- `Platform.defaultConfigPath`（`VOICE_SWITCH_CONFIG`）と、`AppDelegate` が設定を読む起動処理。

## 実行は 2 段

1. 変更のたび（`tests/check.sh` に入っている。6 秒ほど）。

   ```sh
   sh .claude/skills/verify-config-launch/check.sh [base-commit]
   ```

   ```sh
   sh .claude/skills/verify-config-launch/windows.sh [base-commit]
   ```

   上が macOS、下が Windows。Windows 側も `tests/check.sh` に入っている（数秒。dotnet は `PATH` か `~/.dotnet/dotnet`。未コミットの変更は `dotnet/VoiceSwitch.Windows.Core` で見る）。
   基準は引数、無ければ `origin/main`（それも無ければ `main`）との merge-base。それが HEAD と同じで `Sources/` に未コミットの変更が無いときは、自分自身との比較で空振りしないよう HEAD~1 を使う。使った基準は先頭に表示する。
2. PR の前。下の確認項目 1 と、検査が本当に壊れを拾うかの確認を行う。

   ```sh
   sh .claude/skills/verify-config-launch/mutants.sh
   ```

   作業ツリーの `Sources` を一時フォルダへ写し、そこの `Config.swift` などをわざと壊して「今」側にし、壊していない作業ツリーを基準にして同じ入力を読ませる。どの壊し版も FAIL を 1 つ以上出せば PASS。1 つでも見逃したら、検査（入力か比較）が弱くなっている。

## 確認項目

順に行う。項目 1 を先に置くのは、症状が実機で見えるものだから。モデルが通っても項目 1 の代わりにはならない。

1. **実機の症状を見る。** `make build` のあと、読めない設定を指して `--check` を動かす。`--check` は `ConfigFile` の読み込みを最初に行い、失敗すると音声の処理に入る前に止まるので、読めない側はこれで確かめられる。

   ```sh
   make build
   d=$(mktemp -d); python3 .claude/skills/verify-config-launch/make_inputs.py "$d"
   VOICE_SWITCH_CONFIG="$d/config.example.json-minus-wakeWords.json" .build/release/voice-switch --check
   ```

   期待: `fatal: DecodingError.keyNotFound` を含む行が出て、終了コードが 1。`--check` は起動より厳しく、どの設定も読まないキーがあると `fatal: … unknown config keys` で止まる（`ConfigFile(path:strict:)`。起動時は警告だけ）。このため `-plus-` の入力では、`--check` の `fatal:` は起動できない証拠にならない。今のコードが読めないと検査が言った入力（FAIL 行に出る名前）に差し替えて、同じ症状が出ることを確かめる。読める側は、`--check` が読み込みのあとに音声認識のモデルを用意して録音を処理するため、設定の読み込みだけを見る道具にならない（未検証）。読める側の確認は `check.sh` が担う。
2. **差分検査。** `check.sh` が 0 で終わる。基準と、`PASS every config the base accepted is still accepted` が出る。Windows は `windows.sh` が 0 で終わり、`PASS every config the base ConfigLoader accepted is still accepted` が出る。
3. **失敗した再読み込みの挙動。** `check.sh` の中で、正しい設定を読んだあと壊れた JSON に書き換えて `reloadIfChanged` を呼び、設定が前のままで、ログに `config reload failed` が出ることを確かめる（`log()` は標準出力へ書くので、呼び出しの間だけ標準出力をファイルへ付け替えて拾う）。
4. **モデル。** `ConfigLaunch.tla` の Design（`Gate = TRUE`）が通り、Mutant（`Gate = FALSE`）が `NoLockout` の違反で落ちる。Mutant が通ってしまったら、モデルが何も守っていない。

## 検査の中身

- `make_inputs.py`: ルートの `config.example*.json` と、基準のコミットにある `config.example*.json` のそれぞれについて、そのもの、オブジェクトのキーを 1 つずつ抜いたもの（入れ子も配列の中も）、各オブジェクトに未知のキーを足したものを作る。名前は変えた中身を表す（例 `config.example.json-minus-dictation.endSilenceMs`）。コメントや末尾のカンマが付いた例（Windows 用）は、そのものを書かれたまま使い、変種はコメントと末尾のカンマを文字列の外だけ除いて作る。コメントの付いた例には、書かれたままの中身の最後の `}` の前にカンマを 1 つ足した `-trailing-comma` も作る（C# の読み手が末尾のカンマを読めるのは `AllowTrailingCommas` があるからで、コミットされた例には末尾のカンマが無い）。基準の例から作った入力は、同じ名前・同じ中身のものが今の側にあれば重ねず、中身が違えば `base-` を頭に付けて足す。今の側で消した例も、これで検査に残る。
- `harness/main.swift`: 本物の `ConfigFile(path:)` に各ファイルを読ませ、`ACCEPT` か `REJECT` を 1 行ずつ出す。`tests/core_sources.py` の `config-launch` に入力ファイルを登録してあり、両側とも、自分のコミットの `tests/core_sources.py` の一覧で組む。基準側は `git show <base>:tests/core_sources.py` で一覧を読み、そこに並ぶファイルを `git show <base>:<path>` で取り出す。型を別ファイルへ移しただけの変更は、これで壊れと見なされない。基準に `config-launch` の一覧が無いときだけ今の一覧を使い、その旨を `note:` で表示する。一覧にあるファイルが基準に無ければ、理由を書いて止まる。
- `harness-cs/`: Windows 側。本物の `ConfigLoader.Load` に各ファイルを読ませ、`ACCEPT` か `REJECT` を 1 行ずつ出す（例外はすべて `REJECT`。トレイはどの例外でも起動しない）。`windows.sh` は基準のコミットから `dotnet/VoiceSwitch.Windows.Core`、`dotnet/Directory.Build.props`、埋め込む `silero_vad.onnx` を同じ配置で取り出し、今のハーネスをその木の同じ場所へ写して組む。今の側は作業ツリーで組む。どちらの側も、その木のハーネスのフォルダの中で組むので、SDK はその木の `global.json`（基準側は基準のコミットにあるもの）で決まる。終了コードは、読めなくなった入力があれば 1（FAIL 行に入力名が出る）、検査自体が動かなければ 2。ハーネスの実行が失敗したときと、基準側が自分のコミットの `config.example*.json`（書かれたまま）を 1 つでも読めないときも 2 で、比較の結果とは見なさない。`mutants.sh` の Windows の壊し版は `windows.sh --tree <写し>` で、作業ツリーを基準に、壊した写しを今の側にして比べる。`windows.sh` が 1 で終わり、入力名の FAIL 行を出したときだけ、壊し版を捕まえたと数える。
- 判定は受理か拒否だけ。エラー文や件数は比べない。基準が受理して今が拒否した入力があれば、その名前と「この設定の利用者は起動できなくなる」を表示して終了コード 1。新しく受理されるようになった入力は構わない。
- `ConfigLaunch.tla`: 設定の編集、再読み込み、終了、起動、新しい版の導入の並びを全部試す。`Gate` は、この検査を通った版かどうか。不変条件 `NoLockout` は「設定ファイルを自分で壊していない利用者が、起動できない状態にならない」。

## 本当の壊れか、検査側の誤りか

- FAIL 行に入力名が出たら、まず確認項目 1 で本物のバイナリに同じ入力を読ませる。`unknown config keys` 以外の `fatal:` が出れば本物の壊れ。出なければ、ハーネスの入力ファイルの不足（`tests/core_sources.py` の `config-launch`）を疑う。
- Windows の FAIL 行に入力名が出たら、その入力だけを今の C# のハーネスに読ませ直す。

   ```sh
   d=$(mktemp -d); python3 .claude/skills/verify-config-launch/make_inputs.py "$d"; mkdir "$d/one"; cp "$d/<FAIL 行の名前>" "$d/one/"
   ~/.dotnet/dotnet build .claude/skills/verify-config-launch/harness-cs/ConfigLaunch.csproj -c Release -o "$d/h"
   ~/.dotnet/dotnet "$d/h/config-launch.dll" "$d/one"
   ```

   名前が `base-` で始まるときは、基準のコミットの `config.example*.json` を `git show <基準>:<例の名前>` で別のフォルダへ書き出し、そのフォルダを `make_inputs.py` の 2 つ目の引数に渡す。`REJECT` が出れば今のコードの壊れ。`git diff <基準> -- dotnet/VoiceSwitch.Windows.Core` で、`ConfigLoader.Load` / `Validate` と設定の record のどこがその入力を拒むかを探す。`ACCEPT` が出れば、FAIL は検査側（基準の木の取り出しか組み方）を疑う。
- `harness did not compile`、`harness did not build`、`answered for a different number of files`（`windows.sh` では終了コード 2）は、検査側の誤り（ハーネスが基準か今のどちらかの API に合わなくなった）。設定の壊れではない。
- `harness did not run`、`stopped on a failing step`、`rejects its own committed example`（どれも `windows.sh` の終了コード 2）も検査側の誤り。最後のものは、ICU が無い（`DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1` など）ように、ハーネスの動く環境がアプリと違うときに出る。両側がほとんどの入力を拒むので、比べても差が出ず、PASS に見えてしまう。
- TLA+ の Design が落ちたら、モデルの動作か `Gate` の意味を変えていないか見る。Mutant が通ったら、モデルから「古い版だけが受理するファイル」が消えている。結果は必ず `/statechart` スキルで読む（違反は最短の並びを平易な言葉で、通過は状態の図で）。

## 意図した変更のとき

キーの削除や検査の厳格化を意図して行う場合でも、この検査を弱めたり、許可リストに入れたりしない。利用者（リポジトリの持ち主）が、起動できなくなる人が出ることを承知で決める。決まったら、PR の説明に「どの入力が読めなくなり、利用者は何を直すか」を書き、利用者の了承を引用する。検査はその PR では落ちたままで、マージ後に基準が進んで通る。決まっていないなら、キーは任意のまま残し、新しい検査は警告ログにとどめる。

## 見ないもの

- 利用者の実際の設定ファイル。見るのはリポジトリにコミットされた `config.example*.json` と、そこから作った変種だけ。例に無いキー（たとえば `dictation.triage` 以下）の検査の厳格化は、この検査では拾えない。入力はキーの有無だけを変え、値は変えない。範囲外の時間設定を拒まずに丸めること（`Config.clampTimings`）は `tests/macos/ConfigUnknownKeys` が検査する。
- Python 側（`scripts/`）の設定の読み方。
- Windows の実機の ICU とロケールの振る舞い。`harness-cs/` は手元（macOS か Linux）の .NET と ICU で動くので、`locale` の読み方などが実機の Windows と違うことがある（未検証）。
- 実行中の再読み込みでの、受理した値の中身の正しさ。

## 対象と同期

対象（`covers.txt`）: `Config.swift` の各設定型と `ConfigFile`、`VoiceSwitchConfig.cs` の `ConfigLoader` と設定の record、`WakeSafety.swift` の `NoWakeWordConfig`、`Platform.defaultConfigPath`、`MacApp.swift` の `AppDelegate`、`main.swift` の `--check`、`config.example*.json`。

Sync commit: `f608a01`。検査が今のコードを説明していると確かめたあとにだけ、この値を進める。
