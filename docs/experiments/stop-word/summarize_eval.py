#!/usr/bin/env python3
"""Summarize --stop-eval JSONL outputs into a Markdown comparison table."""

from __future__ import annotations

import argparse
import json
import math
from collections import defaultdict
from pathlib import Path
from typing import Any


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("files", nargs="+", type=Path, help="JSONL result files from --stop-eval")
    parser.add_argument("--max-failures", type=int, default=12, help="Max failure examples per mode")
    return parser.parse_args()


def percentile(values: list[int], q: float) -> str:
    if not values:
        return "-"
    ordered = sorted(values)
    idx = min(len(ordered) - 1, max(0, math.ceil(q * len(ordered)) - 1))
    return str(ordered[idx])


def ratio(num: int, den: int) -> str:
    if den == 0:
        return "-"
    return f"{num}/{den} ({100.0 * num / den:.1f}%)"


def load_records(paths: list[Path]) -> list[dict[str, Any]]:
    records: list[dict[str, Any]] = []
    for path in paths:
        for line in path.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if not line:
                continue
            obj: Any = json.loads(line)
            if isinstance(obj, dict):
                records.append(obj)
    return records


def main() -> int:
    args = parse_args()
    records = load_records(args.files)
    if not records:
        print("No records found.")
        return 0

    groups: dict[tuple[str, str], list[dict[str, Any]]] = defaultdict(list)
    for rec in records:
        key = (str(rec.get("mode", "?")), str(rec.get("split", "?")))
        groups[key].append(rec)

    print("| mode | split | pos recall (all) | ed recall | ストップ recall | neg_real FP | hard_neg FP | p50 ms | p95 ms | failed |")
    print("|---|---|---:|---:|---:|---:|---:|---:|---:|---:|")
    for (mode, split) in sorted(groups.keys()):
        rows = groups[(mode, split)]
        pos_all = [r for r in rows if r.get("expected_word") is not None]
        pos_ed = [r for r in pos_all if str(r.get("expected_word", "")).lower() == "ed"]
        pos_stop = [r for r in pos_all if r.get("expected_word") == "ストップ"]
        neg_real = [r for r in rows if r.get("expected_word") is None and r.get("category") == "neg_real"]
        hard_neg = [r for r in rows if r.get("expected_word") is None and str(r.get("category", "")).startswith("hard_neg")]
        latencies = [int(r["elapsed_ms"]) for r in rows if isinstance(r.get("elapsed_ms"), int)]
        rec_failed = sum(1 for r in rows if r.get("recognizer_failed") is True)

        print(
            f"| {mode} | {split} "
            f"| {ratio(sum(1 for r in pos_all if r.get('matched')), len(pos_all))} "
            f"| {ratio(sum(1 for r in pos_ed if r.get('matched')), len(pos_ed))} "
            f"| {ratio(sum(1 for r in pos_stop if r.get('matched')), len(pos_stop))} "
            f"| {ratio(sum(1 for r in neg_real if r.get('matched')), len(neg_real))} "
            f"| {ratio(sum(1 for r in hard_neg if r.get('matched')), len(hard_neg))} "
            f"| {percentile(latencies, 0.50)} "
            f"| {percentile(latencies, 0.95)} "
            f"| {rec_failed} |"
        )

    by_mode: dict[str, list[dict[str, Any]]] = defaultdict(list)
    for rec in records:
        by_mode[str(rec.get("mode", "?"))].append(rec)

    print("\n## Failure diagnostics")
    for mode in sorted(by_mode.keys()):
        rows = by_mode[mode]
        misses = [r for r in rows if r.get("expected_word") is not None and not r.get("matched")]
        fps = [r for r in rows if r.get("expected_word") is None and r.get("matched")]
        if not misses and not fps:
            continue
        print(f"\n### {mode} (miss={len(misses)}, fp={len(fps)})")
        for r in misses[: args.max_failures]:
            alts = r.get("alternatives") or []
            alt_hit = any(
                str(r.get("expected_word", "")).lower() in str(a).lower()
                for a in alts
            )
            print(
                f"- MISS `{r.get('id')}` expected=`{r.get('expected_word')}` "
                f"raw_detected={r.get('raw_detected')} primary=`{r.get('primary_text')}` "
                f"alt_contains_word={alt_hit} alts={len(alts)}"
            )
        for r in fps[: args.max_failures]:
            print(
                f"- FP `{r.get('id')}` category=`{r.get('category')}` "
                f"detected=`{r.get('detected_word')}` source=`{r.get('source')}` "
                f"primary=`{r.get('primary_text')}`"
            )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
