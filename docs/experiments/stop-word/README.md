# ストップワード認識改善 実験キット

`data/` と `results/` は `.gitignore` 対象。モード一覧とオプションは `.build/debug/voice-switch --stop-eval` および各スクリプトの `--help` を正本とする。

## 手順

```sh
python3 docs/experiments/stop-word/build_negatives.py
~/t/record-stop-word.sh
cat docs/experiments/stop-word/data/negatives.jsonl docs/experiments/stop-word/data/recorded.jsonl \
  > docs/experiments/stop-word/data/all.jsonl
swift build
.build/debug/voice-switch --stop-eval docs/experiments/stop-word/data/all.jsonl \
  --out docs/experiments/stop-word/results/eval.jsonl
python3 docs/experiments/stop-word/summarize_eval.py docs/experiments/stop-word/results/eval.jsonl
```

## 実使用の失敗率と、保存した録音の再生

```sh
# 最初の「ストップ」で止まらなかった割合を、アプリのログと Superwhisper の録音から数える（110 件で約 15 分）
python3 docs/experiments/stop-word/measure_field.py --since 2026-12-23T09:08 --out docs/experiments/stop-word/results/field.jsonl
# data/recordings.jsonl の録音を、本番と同じ処理に流す（録音の表示が画面に出る）
python3 docs/experiments/stop-word/replay_recordings.py --rep 3 > docs/experiments/stop-word/results/replay-stop.jsonl
python3 docs/experiments/stop-word/replay_recordings.py --summary docs/experiments/stop-word/results/replay-stop.jsonl
# 今の方式（today）と、貼り付けの直前まで取り消せる停止（hold）を同じ録音で比べる
python3 docs/experiments/stop-word/replay_recordings.py --variant today --variant hold --rep 2 --jobs 2 > docs/experiments/stop-word/results/hold-stop.jsonl
# 停止語の後に言葉が続く例と、紛らわしい語の合成音声で比べる
python3 docs/experiments/stop-word/replay_synthetic.py --rep 2
# Superwhisper に残った録音から data/recordings.jsonl を作る（label は stop / none / noise）
python3 docs/experiments/stop-word/build_recordings.py
# 停止語の無い録音と、録音してもらった例文（紛らわしい語を含む）で誤停止を数える
python3 docs/experiments/stop-word/replay_recordings.py --label none --limit 124 --condition plain --variant today --variant hold --jobs 4
python3 docs/experiments/stop-word/replay_recordings.py --manifest docs/experiments/stop-word/data/recorded.jsonl --label none --condition plain --variant hold
# 秒数やしきい値を変えて、結果の変わる録音の割合を見る（again は同じ設定をもう一度流したばらつき）
python3 docs/experiments/stop-word/replay_recordings.py --condition plain --variant hold --setting base --setting again --setting "result 3000 ms" > docs/experiments/stop-word/results/settings.jsonl
python3 docs/experiments/stop-word/replay_recordings.py --changed docs/experiments/stop-word/results/settings.jsonl
```

## 冒頭マージの録音検証

起動中の VoiceSwitch に例文を話し、貼り付けられた文の重複・欠落・停止語の残りを判定する。結果は `results/merge.jsonl` に残る。

```sh
python3 docs/experiments/stop-word/record_merge.py            # 20 文を 1 回ずつ
python3 docs/experiments/stop-word/record_merge.py --rounds 4 # 80 回
```

## 合格ライン（`heldout`）

- 正例再現率: 全体 95% 以上（各語 90% 以上）
- 誤停止率（FP）: `neg_real` 0%、`hard_neg_*` 2% 未満
- 推論遅延（3 秒窓）: p50・p95 とも 150 ms 以下
