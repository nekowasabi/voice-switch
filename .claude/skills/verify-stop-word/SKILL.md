---
name: verify-stop-word
description: macOS版Voice Switchの停止語を変更したとき、TLA+と実アプリの音声再生で誤停止・未終了・HUD確定の100ms期限を検査し、実機の99%目標を採点する。
---

# 停止語の検証

[検証項目 S1〜S5](../../../docs/requirements/stop-word.md) と [機能一覧](features/README.md) を使用する。リポジトリ直下で実行する。Windowsは対象外。

## Launch

```sh
V=.claude/skills/verify-stop-word
swift build -c release --product voice-switch
```

常駐起動は不要。下の再生手順が毎回一時ホームと設定を作り、ビルドした実行ファイルを `--simulate 音声ファイル replay` で起動する。通常の `--simulate` や `make` は使用しない。実際の貼り付けや常駐アプリの入れ替えが起こり得る。

## Doctor

```sh
python3 -B "$V/verify.py" doctor
```

ログイン中のMacで実行。Kyoko、変換コマンド、Everystate、Swift、ビルド時刻と `--vad-selftest` を確認し、READY が出てから進む。自己診断は通常のモデル配置を前提とする。Apple Speech が利用可能かは再生の認識結果で判定する。同時測定はHUDと計算資源を取り合うため避ける。

## Drive

```sh
set -eu
E=$(mktemp -d .build/stop-check.XXXXXX)
echo "$E"
python3 -B "$V/verify.py" models > "$E/models.log"
python3 -B tests/voice-control/replay.py --audio-dir "$E/audio" \
 --case separate --case inline --case stop-alone --case quoted --case pause \
 --case video-stop --case overlap > "$E/trials.jsonl"
rc=0
python3 -B "$V/verify.py" replay "$E/trials.jsonl" > "$E/result.log" || rc=$?
cat "$E/result.log"
test -s "$E/trials.jsonl" && test -s "$E/models.log" && test -s "$E/result.log"
echo "gate=$rc"
exit "$rc"
```

独立したシェルで実行する。検査器の境界試験は `python3 -B "$V/test_verify.py"`。反例の全遷移は `everystate -json -config "$V/Strict.cfg" "$V/StopDeadline.tla"` で取得できる（終了値12）。Rush、Stuck も同様。

## Evidence

- 出力先は表示された `.build/stop-check.XXXXXX/`。音声、入力のハッシュ、語末、認識、状態遷移、描画、終了理由、本文、モデル検査結果を保存する。モデルの EXPECTED は指定した違反を検出したという意味。
- 再生では全7条件を要求する。終了値0でも実機判定は保留。起動失敗・停止失敗・本文不一致・遅延を分けて読む。時刻は語末からのミリ秒。候補は preview_draw_ms、確定は confirmed_ms、AppKit描画は draw_ms。空欄は成功に含めない。
- `submitAndArm` は再生時に引き渡さない。録音本文を保管して cut を記録し、`stopHold` の停止だけは hold・result・verdict を記録する。cuts と body を照合する。外部送信や実画面反映の証拠には使わない。実機の試験用宛先で入力先、本文、送信回数も確認する。

## モデルと対応コード

同期コミットは `bf5a0a3`（`StopHold` と `HoldSilence`）。モデルが前提にする行は [anchors.tsv](anchors.tsv) にあり、変わると `tests/test_model_anchors.py` が落ちる。`StopDeadline` と `StopRecovery` は、停止を取り消せない録音（`undoable` が偽）だけを表す。

| モデル | 対応コード |
|---|---|
| `StopHold` の `Listen`・`HearStop`・`HearWords` | `StopHold.startListening` と 2 つの `finishListening` |
| `StopHold` の `Result`・`OldResult` | `PasteTicket.decide`、`Listener.submit` の `earlier` の待ち |
| `HoldSilence` の `Frame` | `Listener.consume` の 1 フレーム。`observe`、`finishListening`、`startListening` の順 |
| `HoldSilence` の `Settled` | `StopHold.settled` と `Listener.consume` の `listened` |

`SlowListen` と `NoStopWords` は今のコードを表し、`SilenceEnds` の違反が期待値。聞き取りの途中で新しい声が入り、その声から 1.5 秒以上たって聞き取りが終わるか、停止語が 1 つも無いと、無音では録音が終わらず `maxSeconds` まで続く。`HoldSilence.cfg` は直し方の案で、聞いていない声が残る間は聞き直し、停止語が無ければ待たない。製品を直したら `Repaired` を外し、この 2 つの設定も消す。

モデル外: 録音に戻った後にウェイクワードで置き換わり、前の停止の本文を出し直す経路。前の引き渡しを待つ間に別の録音が `handoffBusy` を取る場合。

## Cleanup

各プロセスは再生終了時に自動終了する。既存の replay.py が時間切れ時も自分の子プロセスを回収し、一時ホームだけを片付ける。常駐アプリを終了しない。証拠は上記の場所に残し、ビルド領域の消去前に必要な分を退避する。

## Helpers

認識だけを比べるときは `.build/release/voice-switch --stop-eval 一覧.jsonl --modes h0,prod --pad-silence-ms 90` を使う。h0 は第一候補だけ、prod は製品と同じ代替候補つき。一覧の書式と合格ラインは [実験キット](../../../docs/experiments/stop-word/README.md)。`source` が `prod:alt0` のように alt なら代替候補での一致。先読みの再利用、無音待ち、HUD は通らないので、上の再生の代わりにはならない。

実機は [採点条件](../../../docs/requirements/stop-word.md) に従う。収録済みの `device.jsonl` があるディレクトリを E として実行する。

```sh
python3 -B tests/voice-control/score.py "$E/device.jsonl" > "$E/groups.json"
python3 -B "$V/verify.py" device "$E/device.jsonl"
```

1行1試行。score.py の形式で source は device、variant は candidate、id は一意、context は条件名。kind は stop と none の両方を含める。全行に correct、expected_body、body、false_wakes、false_stops、expected_sends、sends が必要。stop の correct は本人の指示でその録音だけが一度終了し宛先が正しいときだけ真。anchor_ms、confirmed_ms、painted_ms を同期し、失敗時の未観測値は null。none は exposure_ms と実測した誤動作回数を記録。観測不能は correct を null にする。事前に固定した全行が揃ったことを試行台帳と照合し、実画面映像と宛先記録を保存する。
