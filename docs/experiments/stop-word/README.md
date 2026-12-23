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
